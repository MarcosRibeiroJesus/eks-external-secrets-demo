#!/usr/bin/env bash
# Diagnóstico de "ExternalSecret não sincroniza / Argo CD OutOfSync".
# Uso: ./scripts/eso-diagnose.sh <application> <namespace> <externalsecret>
# Requer: kubectl e argocd (logado).
set -uo pipefail
export PYTHONIOENCODING=utf-8
APP="${1:?application}"; NS="${2:?namespace}"; ES="${3:?externalsecret}"

echo "=== [Laço A] Argo CD: Git -> cluster"
argocd app get "$APP" -o json 2>/dev/null | python -c '
import json,sys
a=json.load(sys.stdin); s=a["status"]; op=s.get("operationState",{})
print("sync      :", s["sync"]["status"], "| health:", s["health"]["status"])
print("revisão   :", s["sync"].get("revision","")[:7], "(é o commit da pipeline?)")
print("último op :", op.get("phase"), "-", (op.get("message") or "")[:300])
for c in s.get("conditions",[]) or []: print("condição  :", c["type"], "-", c["message"][:300])
for r in s.get("resources",[]):
    if r.get("status")!="Synced": print("OutOfSync :", r["kind"], r["name"], "| requiresPruning=", r.get("requiresPruning",False))
'
echo "--- argocd app diff (o que exatamente difere)"
argocd app diff "$APP" 2>&1 | head -60
echo
echo "=== [Laço B] ESO: AWS -> Secret"
kubectl -n "$NS" get externalsecret "$ES" -o json 2>/dev/null | python -c '
import json,sys
o=json.load(sys.stdin); st=o.get("status",{})
print("apiVersion vivo :", o["apiVersion"], "| generation:", o["metadata"]["generation"], "| observed:", st.get("syncedResourceVersion","-"))
print("refreshTime     :", st.get("refreshTime"))
for c in st.get("conditions",[]): print("condição        :", c["type"], c["status"], c.get("reason"), "-", (c.get("message") or "")[:200])
print("spec.data keys  :", [d["secretKey"] for d in o["spec"].get("data",[])])
' || echo "ExternalSecret $ES não existe no cluster"
TGT=$(kubectl -n "$NS" get externalsecret "$ES" -o jsonpath='{.spec.target.name}' 2>/dev/null); TGT=${TGT:-$ES}
kubectl -n "$NS" get secret "$TGT" -o json --show-managed-fields 2>/dev/null | python -c '
import json,sys
o=json.load(sys.stdin); m=o["metadata"]
print("Secret", m["name"], "| chaves:", sorted((o.get("data") or {}).keys()))
print("  dono          :", [r["kind"]+"/"+r["name"] for r in m.get("ownerReferences",[])] or "NENHUM")
print("  managers      :", sorted({f["manager"] for f in m.get("managedFields",[])}))
print("  tracking argo :", m.get("annotations",{}).get("argocd.argoproj.io/tracking-id"), "| label instance:", m.get("labels",{}).get("app.kubernetes.io/instance"))
' || echo "Secret $TGT não existe"
