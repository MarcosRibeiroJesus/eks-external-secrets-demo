"""Gera docs/architecture.drawio (abre no app.diagrams.net) com toda a arquitetura da POC.

Uso:  python scripts/gen-architecture-drawio.py            -> docs/architecture.drawio
      python scripts/gen-architecture-drawio.py --preview  -> também ./architecture-preview.svg (caixas e setas
                                                              retas, só para conferir o layout)

As coordenadas de filhos são relativas ao container pai (regra do draw.io).
"""
from __future__ import annotations

import sys
from pathlib import Path
from xml.sax.saxutils import escape, quoteattr

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "docs" / "architecture.drawio"
SCRATCH = Path.cwd()  # a prévia é só para conferência: gere fora do repositório
PREVIEW_SVG = SCRATCH / "architecture-preview.svg"

# ----------------------------------------------------------------------------- estilos
C = {  # (fill, stroke)
    "ext": ("#F5F5F5", "#666666"),
    "github": ("#24292E", "#24292E"),
    "helm": ("#E8E1F5", "#6A4C93"),
    "aws": ("#FFFFFF", "#232F3E"),
    "region": ("#FFFFFF", "#147EBA"),
    "vpc": ("#F4F0FF", "#8C4FFF"),
    "public": ("#E9F3E6", "#7AA116"),
    "private": ("#E6F2F8", "#147EBA"),
    "eks": ("#FFF4E5", "#ED7100"),
    "ns": ("#FFFFFF", "#ED7100"),
    "net": ("#E6E0F8", "#8C4FFF"),
    "svc": ("#FFFFFF", "#147EBA"),
    "sec": ("#FDE8E8", "#DD344C"),
    "k8s": ("#E8EEF9", "#326CE5"),
    "argo": ("#FCEBDD", "#EF7B4D"),
    "note": ("#FFF9C4", "#C9A800"),
}
FLOW = {  # cor das setas por fluxo
    "F1": "#1F6FEB",  # requisição
    "F2": "#D1242F",  # secrets
    "F3": "#1A7F37",  # deploy
    "F4": "#8250DF",  # helm
    "F5": "#E8710A",  # escala
    "F6": "#6E7781",  # acesso argo
    "CERT": "#0E8A8A",  # certificados
    "NET": "#000000",  # saída internet
}

cells: list[str] = []
geo: dict[str, tuple[float, float, float, float]] = {}  # absoluto, para a prévia
labels: dict[str, str] = {}
kinds: dict[str, str] = {}


def _style_box(kind: str, container: bool, extra: str = "") -> str:
    fill, stroke = C[kind]
    font = "#FFFFFF" if kind == "github" else "#1B1F24"
    s = (f"rounded=1;whiteSpace=wrap;html=1;fillColor={fill};strokeColor={stroke};fontColor={font};"
         f"fontSize=11;arcSize=6;")
    if container:
        s += "container=1;collapsible=0;verticalAlign=top;align=left;spacingLeft=8;spacingTop=4;fontStyle=1;fontSize=12;"
        if kind in ("public", "private", "region", "aws"):
            s += "dashed=1;" if kind in ("public", "private") else ""
    return s + extra


def box(cid: str, label: str, x: float, y: float, w: float, h: float, kind: str,
        parent: str = "1", container: bool = False, extra: str = "") -> str:
    px, py = (0, 0) if parent == "1" else geo[parent][:2]
    geo[cid] = (px + x, py + y, w, h)
    labels[cid] = label
    kinds[cid] = kind
    cells.append(
        f'<mxCell id={quoteattr(cid)} value={quoteattr(label)} style={quoteattr(_style_box(kind, container, extra))} '
        f'vertex="1" parent={quoteattr(parent)}><mxGeometry x="{x}" y="{y}" width="{w}" height="{h}" as="geometry"/></mxCell>'
    )
    return cid


edges: list[tuple[str, str, str, str, bool]] = []


def edge(src: str, dst: str, label: str, flow: str, dashed: bool = False) -> None:
    edges.append((src, dst, label, flow, dashed))
    color = FLOW[flow]
    style = (f"edgeStyle=orthogonalEdgeStyle;rounded=1;html=1;strokeColor={color};strokeWidth=2;"
             f"fontSize=10;fontColor={color};endArrow=block;endFill=1;labelBackgroundColor=#FFFFFF;"
             + ("dashed=1;" if dashed else ""))
    eid = f"e{len(edges)}"
    cells.append(
        f'<mxCell id="{eid}" value={quoteattr(label)} style={quoteattr(style)} edge="1" parent="1" '
        f'source={quoteattr(src)} target={quoteattr(dst)}><mxGeometry relative="1" as="geometry"/></mxCell>'
    )


B = "<b>{}</b><br>{}".format  # título + detalhe

# ----------------------------------------------------------------------------- fora da AWS
box("user", B("Cliente", "curl / navegador"), 40, 60, 120, 60, "ext")
box("op", B("Operador / Dev", "IP liberado /32"), 180, 60, 130, 60, "ext")

box("gh", "GitHub", 20, 160, 300, 440, "github", container=True)
box("gh_repo", B("Repo GitHub", "&lt;seu-usuario&gt;/<br>eks-external-secrets-demo · main"), 20, 40, 260, 80, "ext", "gh")
box("gh_actions", B("GitHub Actions", "ci.yaml: build · testes · push ECR<br>commit da tag no kustomization"), 20, 140, 260, 80, "ext", "gh")
box("gh_oidc", B("OIDC provider", "token.actions.githubusercontent.com<br>subject imutável (IDs)"), 20, 240, 260, 80, "ext", "gh")
box("gh_key", B("Deploy key argocd-readonly", "SSH ed25519 · somente leitura"), 20, 340, 260, 80, "ext", "gh")

box("helm", "Repositórios Helm (públicos)", 20, 630, 300, 340, "helm", container=True)
for i, (cid, txt) in enumerate([
    ("h_eso", "charts.external-secrets.io<br>external-secrets 2.15.0"),
    ("h_keda", "kedacore.github.io/charts<br>keda 2.21.1"),
    ("h_lbc", "aws.github.io/eks-charts<br>aws-load-balancer-controller 3.8.0"),
    ("h_cm", "charts.jetstack.io<br>cert-manager v1.21.3"),
    ("h_ms", "kubernetes-sigs.github.io/metrics-server<br>metrics-server 3.14.0"),
]):
    box(cid, txt, 20, 40 + i * 58, 260, 50, "ext", "helm")

box("legend", "Legenda (cor da seta = fluxo)", 20, 1000, 300, 330, "note", container=True)
for i, (k, txt) in enumerate([
    ("F1", "F1 requisição do cliente"), ("F2", "F2 secret AWS → pod"), ("F3", "F3 deploy (CI + GitOps)"),
    ("F4", "F4 plataforma via Helm"), ("F5", "F5 escala (KEDA)"), ("F6", "F6 acesso ao Argo CD"),
    ("CERT", "certificados de webhook"), ("NET", "saída para internet (NAT)"),
]):
    box(f"lg_{k}", f'<font color="{FLOW[k]}"><b>━━▶</b></font> {txt}', 20, 40 + i * 34, 260, 28, "note", "legend",
        extra="align=left;spacingLeft=6;strokeColor=none;")

# ----------------------------------------------------------------------------- AWS
box("aws", "AWS Cloud · conta &lt;AWS_ACCOUNT_ID&gt;", 360, 20, 2220, 1440, "aws", container=True)
box("region", "Region us-east-1", 20, 40, 2180, 1380, "region", "aws", container=True)

# serviços regionais (fora da VPC)
box("apigw", "API Gateway HTTP API · abc123xyz", 20, 40, 330, 180, "net", "region", container=True)
box("apigw_route", B("Rota GET /hello", "authorization: NONE · stage $default"), 15, 40, 300, 55, "svc", "apigw")
box("apigw_int", B("Integração HTTP_PROXY", "connection_type VPC_LINK → listener NLB"), 15, 105, 300, 60, "svc", "apigw")

box("cw", B("CloudWatch Logs", "/aws/apigateway/hello-api<br>logs do control plane EKS"), 370, 40, 200, 80, "svc", "region")

box("sm", "Secrets Manager", 590, 40, 300, 180, "sec", "region", container=True)
box("sm_db", B("hello-api/db-credentials", 'JSON {"username","password"}'), 15, 40, 270, 60, "sec", "sm")
box("sm_key", B("hello-api/api-key", "texto simples"), 15, 110, 270, 55, "sec", "sm")

box("ecr", B("ECR hello-api", "tags IMMUTABLE · scan on push<br>mantém 20 imagens"), 910, 40, 220, 90, "svc", "region")

box("iam", "IAM", 1150, 40, 560, 180, "sec", "region", container=True)
box("iam_eso", B("Role hello-api-external-secrets", "IRSA · GetSecretValue nas 2 secrets"), 15, 40, 260, 60, "sec", "iam")
box("iam_lbc", B("Role hello-api-aws-lb-controller", "IRSA · ELB / Target Groups / SG"), 285, 40, 260, 60, "sec", "iam")
box("iam_ci", B("Role hello-api-github-ci", "OIDC GitHub · push no ECR"), 15, 110, 260, 60, "sec", "iam")
box("iam_sts", B("AWS STS", "AssumeRoleWithWebIdentity"), 285, 110, 260, 60, "sec", "iam")

box("eks_cp", B("EKS control plane (gerenciado)", "hello-api · Kubernetes 1.34 · eks.39<br>endpoint público"), 1730, 40, 420, 80, "eks", "region")
box("eks_oidc", B("OIDC provider do cluster", "oidc.eks.us-east-1.amazonaws.com/id/EC8FE6…<br>base do IRSA"), 1730, 140, 420, 80, "sec", "region")

# VPC
box("vpc", "VPC 10.42.0.0/16 · vpc-0123456789abcdef0", 20, 250, 2140, 1110, "vpc", "region", container=True)
box("igw", B("Internet Gateway", ""), 960, 30, 200, 45, "net", "vpc")

box("pub", "Subnets públicas", 20, 90, 2100, 160, "public", "vpc", container=True)
box("pub_a", "10.42.48.0/24 · us-east-1a", 20, 30, 1020, 115, "public", "pub", container=True)
box("nat", B("NAT Gateway", "IP público 203.0.113.10<br>saída das subnets privadas"), 20, 35, 240, 65, "net", "pub_a")
box("nlbpub", B("NLB público (Argo CD) · TCP 443", "EIP 203.0.113.21 · cross-zone<br>criado pelo LB Controller · SG: só IP do operador"), 300, 35, 400, 65, "net", "pub_a")
box("pub_b", "10.42.49.0/24 · us-east-1b", 1060, 30, 1020, 115, "public", "pub", container=True)
box("nlbpub_b", B("NLB público · ENI 1b", "EIP 203.0.113.22"), 300, 35, 300, 65, "net", "pub_b")

box("priv", "Subnets privadas · 10.42.0.0/20 (us-east-1a) · 10.42.16.0/20 (us-east-1b) · rota 0.0.0.0/0 → NAT",
    20, 280, 2100, 800, "private", "vpc", container=True)
box("vpclink", B("VPC Link", "ENIs nas subnets privadas<br>SG hello-api-apigw-vpclink"), 20, 40, 230, 80, "net", "priv")
box("nlbint", B("NLB interno hello-api-nlb", "listener TCP :80 · SG hello-api-nlb<br>criado pelo Terraform"), 20, 150, 230, 90, "net", "priv")
box("tg", B("Target Group hello-api-tg", "tipo ip · TCP 8080<br>health: /actuator/health/readiness"), 20, 270, 230, 90, "net", "priv")

box("eks", "EKS data plane · node group 2× t3.medium AL2023 (ip-10-42-9-209 · 1a | ip-10-42-28-214 · 1b) · VPC CNI: pod usa IP da subnet",
    270, 40, 1810, 740, "eks", "priv", container=True)

# namespace hello-api
box("ns_app", "namespace hello-api · Application hello-api (+ eso-lab)", 20, 40, 860, 340, "ns", "eks", container=True)
box("pods", B("Pods hello-api :8080", "Spring Boot 4 + Kotlin · Java 21 · 2-6 réplicas<br>envFrom Secret hello-api-secrets"), 20, 40, 400, 65, "k8s", "ns_app")
box("svc_app", B("Service hello-api", "ClusterIP 80 → 8080"), 440, 40, 190, 65, "k8s", "ns_app")
box("tgb", B("TargetGroupBinding", "targetGroupName hello-api-tg"), 650, 40, 190, 65, "k8s", "ns_app")
box("ss", B("SecretStore", "aws-secrets-manager<br>SecretsManager · us-east-1 · jwt"), 20, 125, 190, 65, "sec", "ns_app")
box("es", B("ExternalSecret", "hello-api-secrets<br>refresh 1m · Owner"), 230, 125, 190, 65, "sec", "ns_app")
box("sec_app", B("Secret hello-api-secrets", "DB_USERNAME · DB_PASSWORD · API_KEY<br>dono: ExternalSecret"), 440, 125, 190, 65, "sec", "ns_app")
box("sa_reader", B("SA hello-api-secrets-reader", "anotação role-arn (IRSA)"), 650, 125, 190, 65, "sec", "ns_app")
box("so", B("ScaledObject", "cpu 60% · cron 8-19h seg-sex"), 20, 210, 190, 65, "k8s", "ns_app")
box("hpa", B("HPA keda-hpa-hello-api", "min 2 · max 6 · dono: ScaledObject"), 230, 210, 190, 65, "k8s", "ns_app")
box("pdb", B("PodDisruptionBudget", "minAvailable 1"), 440, 210, 190, 65, "k8s", "ns_app")
box("sa_app", B("SA hello-api", "sem permissão AWS"), 650, 210, 190, 65, "k8s", "ns_app")
box("eso_lab", B("Laboratório", "ExternalSecret lab-secret (Application eso-lab)"), 20, 290, 820, 38, "note", "ns_app")

# namespace argocd
box("ns_argo", "namespace argocd · Argo CD v3.6.7 (bootstrap: kubectl apply install.yaml)", 900, 40, 890, 340, "ns", "eks", container=True)
box("argo_server", B("argocd-server", "UI · API · gRPC :8080<br>TLS autoassinado"), 20, 40, 200, 65, "argo", "ns_argo")
box("argo_repo", B("argocd-repo-server", "git clone · helm template<br>kustomize build"), 240, 40, 200, 65, "argo", "ns_argo")
box("argo_ctrl", B("application-controller", "diff · sync · prune<br>tracking: annotation"), 460, 40, 200, 65, "argo", "ns_argo")
box("argo_appset", B("applicationset-controller", ""), 680, 40, 190, 65, "argo", "ns_argo")
box("argo_redis", B("argocd-redis", "cache"), 20, 125, 200, 55, "argo", "ns_argo")
box("argo_dex", B("argocd-dex-server", "SSO (não usado)"), 240, 125, 200, 55, "argo", "ns_argo")
box("argo_notif", B("notifications-controller", ""), 460, 125, 200, 55, "argo", "ns_argo")
box("argo_svcpub", B("Service argocd-server-public", "LoadBalancer · loadBalancerClass<br>service.k8s.aws/nlb · EIPs"), 680, 125, 190, 70, "k8s", "ns_argo")
box("argo_keysec", B("Secret repo-eks-external-secrets-demo", "label secret-type=repository<br>chave privada da deploy key"), 20, 205, 300, 70, "sec", "ns_argo")
box("argo_apps", B("Applications", "root → aws-load-balancer-controller · cert-manager<br>external-secrets · keda · metrics-server<br>hello-api · eso-lab"), 340, 205, 530, 115, "argo", "ns_argo")

# namespaces de plataforma
box("ns_eso", "namespace external-secrets", 20, 400, 420, 320, "ns", "eks", container=True)
box("eso_ctrl", B("external-secrets (controller)", "reconcilia ExternalSecret · chama AWS"), 20, 40, 380, 70, "sec", "ns_eso")
box("eso_wh", B("external-secrets-webhook", "valida ExternalSecret/SecretStore"), 20, 130, 380, 70, "sec", "ns_eso")
box("eso_cert", B("external-secrets-cert-controller", "certificado do webhook (rotaciona)"), 20, 220, 380, 70, "sec", "ns_eso")

box("ns_keda", "namespace keda", 460, 400, 420, 320, "ns", "eks", container=True)
box("keda_op", B("keda-operator", "lê ScaledObject · cria/ajusta HPA"), 20, 40, 380, 70, "k8s", "ns_keda")
box("keda_ms", B("keda-operator-metrics-apiserver", "API external.metrics.k8s.io (cron)"), 20, 130, 380, 70, "k8s", "ns_keda")
box("keda_wh", B("keda-admission-webhooks", "valida ScaledObject"), 20, 220, 380, 70, "k8s", "ns_keda")

box("ns_cm", "namespace cert-manager", 900, 400, 420, 320, "ns", "eks", container=True)
box("cm_ctrl", B("cert-manager", "emite Certificates"), 20, 40, 380, 70, "sec", "ns_cm")
box("cm_inj", B("cert-manager-cainjector", "injeta caBundle nos webhooks"), 20, 130, 380, 70, "sec", "ns_cm")
box("cm_wh", B("cert-manager-webhook", "valida recursos do cert-manager"), 20, 220, 380, 70, "sec", "ns_cm")

box("ns_ks", "namespace kube-system", 1340, 400, 450, 320, "ns", "eks", container=True)
box("lbc", B("aws-load-balancer-controller", "2 réplicas · IRSA<br>TargetGroupBinding · Service NLB"), 20, 40, 200, 75, "net", "ns_ks")
box("lbc_cert", B("Certificate", "aws-load-balancer-serving-cert<br>(webhook do LBC)"), 230, 40, 200, 75, "sec", "ns_ks")
box("ms", B("metrics-server", "CPU/memória via kubelet<br>API metrics.k8s.io"), 20, 130, 200, 75, "k8s", "ns_ks")
box("coredns", B("coredns", "add-on EKS · DNS"), 230, 130, 200, 75, "k8s", "ns_ks")
box("cni", B("aws-node (VPC CNI) · kube-proxy", "add-ons EKS"), 20, 220, 200, 75, "k8s", "ns_ks")
box("pia", B("eks-pod-identity-agent", "add-on EKS"), 230, 220, 200, 75, "k8s", "ns_ks")

# ----------------------------------------------------------------------------- setas
# F1 requisição
edge("user", "apigw_route", "F1.1 HTTPS GET /hello", "F1")
edge("apigw_int", "vpclink", "F1.2", "F1")
edge("vpclink", "nlbint", "F1.3 :80", "F1")
edge("nlbint", "tg", "F1.4", "F1")
edge("tg", "pods", "F1.5 IP do pod :8080", "F1")
# F2 secrets
edge("es", "eso_ctrl", "F2.1 reconcilia", "F2")
edge("eso_ctrl", "sa_reader", "F2.2 TokenRequest", "F2", dashed=True)
edge("eso_ctrl", "iam_sts", "F2.3 AssumeRoleWithWebIdentity", "F2")
edge("iam_sts", "iam_eso", "F2.4", "F2", dashed=True)
edge("eso_ctrl", "sm", "F2.5 GetSecretValue", "F2")
edge("eso_ctrl", "sec_app", "F2.6 cria/atualiza", "F2")
edge("sec_app", "pods", "F2.7 envFrom (no start)", "F2")
edge("ss", "es", "store", "F2", dashed=True)
edge("eks_oidc", "iam_eso", "trust", "F2", dashed=True)
# F3 deploy
edge("op", "gh_repo", "F3.1 git push", "F3")
edge("gh_repo", "gh_actions", "F3.2 dispara (app/**)", "F3")
edge("gh_actions", "gh_oidc", "F3.3 token", "F3", dashed=True)
edge("gh_actions", "iam_ci", "F3.4 assume role", "F3")
edge("gh_actions", "ecr", "F3.5 docker push", "F3")
edge("gh_actions", "gh_repo", "F3.6 commit da tag", "F3")
edge("argo_repo", "gh_key", "F3.7 git (SSH)", "F3")
edge("argo_ctrl", "pods", "F3.8 aplica Deployment", "F3")
edge("ecr", "nat", "F3.9 pull da imagem (via NAT)", "F3", dashed=True)
# F4 helm
edge("argo_repo", "helm", "F4.1 helm template", "F4")
edge("argo_ctrl", "ns_eso", "F4.2 aplica charts", "F4", dashed=True)
# F5 escala
edge("ms", "keda_op", "F5.1 CPU", "F5")
edge("so", "keda_op", "F5.2 gatilhos", "F5", dashed=True)
edge("keda_op", "hpa", "F5.3 ajusta", "F5")
edge("hpa", "pods", "F5.4 réplicas", "F5")
# F6 acesso argo
edge("op", "nlbpub", "F6.1 HTTPS 443", "F6")
edge("nlbpub", "argo_server", "F6.2 TCP → :8080", "F6")
edge("argo_svcpub", "nlbpub", "define", "F6", dashed=True)
# LB controller
edge("tgb", "lbc", "lido por", "F1", dashed=True)
edge("lbc", "tg", "registra IPs dos pods", "F1")
edge("lbc", "nlbpub", "cria", "F6", dashed=True)
edge("lbc", "iam_lbc", "IRSA", "F1", dashed=True)
# certificados
edge("cm_ctrl", "lbc_cert", "emite", "CERT")
edge("cm_inj", "lbc", "caBundle", "CERT", dashed=True)
edge("eso_cert", "eso_wh", "certificado", "CERT", dashed=True)
# rede
edge("priv", "nat", "0.0.0.0/0", "NET", dashed=True)
edge("nat", "igw", "", "NET")
edge("eks_cp", "eks", "kubelet ↔ API", "NET", dashed=True)
edge("apigw", "cw", "access log", "NET", dashed=True)

# ----------------------------------------------------------------------------- saída
xml = (
    '<mxfile host="app.diagrams.net"><diagram id="arch" name="Arquitetura POC">'
    '<mxGraphModel dx="2600" dy="1500" grid="1" gridSize="10" guides="1" tooltips="1" connect="1" arrows="1" '
    'fold="1" page="0" pageScale="1" pageWidth="2600" pageHeight="1500" math="0" shadow="0"><root>'
    '<mxCell id="0"/><mxCell id="1" parent="0"/>' + "".join(cells) + "</root></mxGraphModel></diagram></mxfile>"
)
OUT.write_text(xml, encoding="utf-8")
print(f"{OUT} · {len(geo)} caixas · {len(edges)} setas")


def preview() -> None:
    """Prévia grosseira (caixas e setas retas) em SVG, sem dependências, para conferir o layout."""
    import re

    parts = ['<svg xmlns="http://www.w3.org/2000/svg" width="2600" height="1480" font-family="Arial">',
             '<rect width="2600" height="1480" fill="#fff"/>']
    for cid, (x, y, w, h) in geo.items():
        fill, stroke = C[kinds[cid]]
        parts.append(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="4" fill="{fill}" stroke="{stroke}"/>')
        txt = re.sub(r"<[^>]+>", " ", labels[cid].split("<br>")[0]).replace("━━▶", "--")
        color = "#fff" if kinds[cid] == "github" else "#111"
        parts.append(f'<text x="{x + 5}" y="{y + 14}" font-size="11" fill="{color}">{escape(txt[:70])}</text>')
    for s, d, _, f, dashed in edges:
        (sx, sy, sw, sh), (dx, dy, dw, dh) = geo[s], geo[d]
        dash = ' stroke-dasharray="6,4"' if dashed else ""
        parts.append(f'<line x1="{sx + sw / 2}" y1="{sy + sh / 2}" x2="{dx + dw / 2}" y2="{dy + dh / 2}" '
                     f'stroke="{FLOW[f]}" stroke-width="2" opacity="0.6"{dash}/>')
    parts.append("</svg>")
    PREVIEW_SVG.write_text("".join(parts), encoding="utf-8")
    print(PREVIEW_SVG)


if "--preview" in sys.argv:
    preview()
