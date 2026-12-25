# LAB-13-EKS-ENTERPRISE — Kurumsal Kubernetes: AWS EKS, Argo CD, ADOT ve Güvenilirlik Yönetimi

| Seviye | Profil / Araçlar | Açık Portlar |
|---|---|---|
| İleri | AWS EKS 1.37, eksctl 0.234.0, IRSA, Argo CD v3.6.7, cert-manager v1.22.0, ADOT | 8080 ve 4318 (yalnız `kubectl port-forward`) |

---

### Amaç

AWS üzerinde yönetilen kurumsal Kubernetes servisi olan Amazon EKS (Elastic Kubernetes Service) kümesi kurmak; IRSA (IAM Roles for Service Accounts) ile pods-level AWS yetkilendirmesi uygulamak, NovaShop mikroservislerini Argo CD GitOps ile dağıtmak, AWS Distro for OpenTelemetry (ADOT) ile X-Ray'e trace göndermek ve kontrollü bir kesinti/kurtarma (disaster recovery) senaryosunu doğruladıktan sonra sıfır maliyetle eksiksiz temizlik yapmak.

---

### Kazanımlar

- Yönetilen Kubernetes mimarisini (Amazon EKS Control-Plane ve Managed Node Groups) kavramak.
- Kalıcı AWS anahtarları yerine **IRSA (IAM Roles for Service Accounts)** ile pod bazlı en az ayrıcalıklı IAM yetkilendirmesi kurmak.
- Argo CD ile EKS kümesine otomatik GitOps dağıtımı yapmak.
- AWS Distro for OpenTelemetry (ADOT) ile dağıtık izleme ve metrikleri toplamak.
- AWS EKS maliyet tuzaklarından kaçınmak ve lab sonrası tüm kaynakları eksiksiz imha etmek (Cost Discipline).

---

### Ön koşullar

- **Önceki Lablar:** [LAB-06](../LAB-06/README.md), [LAB-09](../LAB-09/README.md) ve [LAB-12](../LAB-12/README.md) tamamlanmış olmalıdır.
- **Yüklü Araçlar:** `aws` CLI v2 (`aws configure` yapılmış), `kubectl` v1.36+, `helm` v3.12+. `eksctl` 1. adımda kurulur.
- **AWS İzinleri:** EKS, CloudFormation, EC2, IAM, VPC oluşturma yetkileri.

> [!CAUTION]
> **KRİTİK MALİYET UYARISI:**  
> Amazon EKS küme yönetim düzlemi (Control-Plane) **saatlik $0.10** ücrete tabidir ve AWS Free Tier kapsamında DEĞİLDİR. Çalışan her worker node (EC2) ve Load Balancer ek ücrete tabidir. Bu lab tamamlandıktan hemen sonra **Cleanup / Rollback** adımları eksiksiz çalıştırılmalıdır!

---

### Mimari

```mermaid
graph TD
    Client([Komutları çalıştırdığınız makine]) -->|kubectl port-forward :8080| UI_Service

    subgraph AWS Cloud us-east-1
        subgraph Amazon EKS Cluster novashop-eks
            UI_Service[Service: novashop-ui] --> UI_Pod[Pod: novashop-ui]
            UI_Pod --> Catalog_Pod[Pod: novashop-catalog<br/>ServiceAccount: IRSA]
            ArgoCD[Argo CD] -->|Helm chart| UI_Pod
            UI_Pod ~~~ ADOT[ADOT Collector DaemonSet<br/>ServiceAccount: IRSA]
        end
        ADOT -->|Trace| XRay[AWS X-Ray]
    end
```

---

### Kullanılan placeholder'lar

| Placeholder | Anlamı | Örnek Biçim |
|---|---|---|
| `<EKS_CLUSTER_NAME>` | EKS küme adı | `novashop-eks` |
| `<AWS_REGION>` | AWS çalışma bölgesi | `us-east-1` |

---

### Adımlar

#### 1. Proje Klasörüne Geçme ve `eksctl` Kurulumu

```bash
cd ~/novashop
```

`eksctl` paketini indirin:

```bash
curl -sLO https://github.com/eksctl-io/eksctl/releases/download/v0.234.0/eksctl_Linux_amd64.tar.gz
```

`/usr/local/bin` içine açın:

```bash
sudo tar -xzf eksctl_Linux_amd64.tar.gz -C /usr/local/bin eksctl
```

İndirdiğiniz arşivi silin:

```bash
rm eksctl_Linux_amd64.tar.gz
```

```bash
eksctl version
```
*Beklenen çıktı:* `0.234.0`

---

#### 2. `eksctl` ile EKS Kümesini Başlatma

Küme dosyasının kopyasını alın:

```bash
cp deploy/eks/eksctl-cluster-config.yaml eks-cluster.yaml
```

API Server'ı yalnız kendi makinenize açmak için IP adresinizi dosyaya yazın:

```bash
sed -i "s/<SUNUCU_IP>/$(curl -s https://checkip.amazonaws.com)/" eks-cluster.yaml
```

```bash
cat eks-cluster.yaml
```
*Açıklama:* 2 adet `t3.medium` node private subnet'te açılır ve tek NAT Gateway kullanılır. `ENABLE_PREFIX_DELEGATION` olmadan bir `t3.medium` node en fazla 17 Pod alır; bu labın Pod'ları 5. adımdaki drain sırasında tek node'a sığmaz.

Kümeyi oluşturun:

```bash
eksctl create cluster -f eks-cluster.yaml
```
*Açıklama:* CloudFormation VPC, control plane ve node group oluşturur (15–20 dakika).  
*Beklenen çıktı:* `EKS cluster "novashop-eks" in "us-east-1" region is ready`

```bash
kubectl get nodes
```
*Beklenen çıktı:* `Ready` durumunda 2 node.

---

#### 3. IRSA (IAM Roles for Service Accounts) Kurulumu

Pod'ların AWS API'lerine kalıcı access key olmadan erişmesi için IAM rolünü ServiceAccount'a bağlayın.

OIDC sağlayıcısını etkinleştirin (küme dosyasında açık olduğu için "already associated" yazar):

```bash
eksctl utils associate-iam-oidc-provider --cluster novashop-eks --region us-east-1 --approve
```

Catalog servisi için IAM rolü ve ServiceAccount oluşturun:

```bash
eksctl create iamserviceaccount --name novashop-catalog-sa --namespace novashop --cluster novashop-eks --region us-east-1 --attach-policy-arn arn:aws:iam::aws:policy/AmazonRDSReadOnlyAccess --approve
```

---

#### 4. Argo CD ile EKS Kümesine Dağıtım

```bash
kubectl create namespace argocd
```

Argo CD'yi kurun (`ApplicationSet` CRD'si büyük olduğu için `--server-side` gerekir):

```bash
kubectl apply -n argocd --server-side --force-conflicts -f https://raw.githubusercontent.com/argoproj/argo-cd/v3.6.7/manifests/install.yaml
```

```bash
kubectl wait --for=condition=available --timeout=300s deployment/argocd-server -n argocd
```

NovaShop Application tanımını uygulayın:

```bash
kubectl apply -f - << 'EOF'
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: novashop-eks-app
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://github.com/hakanbayraktar/novashop.git
    targetRevision: HEAD
    path: charts/novashop
    helm:
      releaseName: novashop
  destination:
    server: https://kubernetes.default.svc
    namespace: novashop
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
      - RespectIgnoreDifferences=true
  ignoreDifferences:
    - group: apps
      kind: Deployment
      jsonPointers:
        - /spec/replicas
EOF
```
*Açıklama:* `releaseName: novashop`, kaynakların `novashop-ui`, `novashop-catalog` adıyla oluşmasını sağlar. `ignoreDifferences`, HPA'nın değiştirdiği replika sayısını Argo CD'nin geri almasını önler.

```bash
kubectl get application -n argocd
```
*Beklenen çıktı:* Birkaç dakika içinde `Synced` ve `Healthy`.

<details><summary><strong>İsteğe bağlı: Argo CD repoya erişemiyorsa chart'ı helm ile kurun</strong></summary>

`SYNC STATUS` alanı `Unknown` kalıyorsa aynı chart'ı yerel klasörden uygulayın:

```bash
helm template novashop charts/novashop -n novashop | kubectl apply -n novashop -f -
```

</details>

Deployment'ların hazır olmasını bekleyin:

```bash
kubectl wait --for=condition=available --timeout=300s deployment --all -n novashop
```

Catalog Pod'unu IRSA ServiceAccount'u ile çalıştırın:

```bash
kubectl set serviceaccount deployment novashop-catalog novashop-catalog-sa -n novashop
```

```bash
kubectl rollout status deployment/novashop-catalog -n novashop
```

Rol ARN'inin Pod'a geldiğini kontrol edin:

```bash
kubectl get pod -n novashop -l app.kubernetes.io/component=catalog -o jsonpath="{.items[*].spec.containers[0].env[?(@.name=='AWS_ROLE_ARN')].value}"
```
*Beklenen çıktı:* `arn:aws:iam::<AWS_ACCOUNT_ID>:role/eksctl-novashop-eks-addon-iamserviceaccount-...`

İkinci bir terminalde mağazayı `port-forward` ile açın:

```bash
kubectl port-forward -n novashop svc/novashop-ui 8080:8080
```

İlk terminale dönüp sayfa başlığını kontrol edin:

```bash
curl -s http://localhost:8080/home | grep -o "<title>[^<]*</title>"
```
*Beklenen çıktı:* `<title>Demo Store</title>`. İkinci terminaldeki `port-forward` komutunu `Ctrl+C` ile durdurun.

---

#### 5. AWS Distro for OpenTelemetry (ADOT) ile İzleme

ADOT eklentisi cert-manager ister. cert-manager'ı kurun:

```bash
kubectl apply -f https://github.com/cert-manager/cert-manager/releases/download/v1.22.0/cert-manager.yaml
```

```bash
kubectl wait --for=condition=available --timeout=300s deployment --all -n cert-manager
```

ADOT eklentisini ekleyin:

```bash
aws eks create-addon --cluster-name novashop-eks --addon-name adot --region us-east-1
```

```bash
aws eks wait addon-active --cluster-name novashop-eks --addon-name adot --region us-east-1
```

Eklenti yalnız OpenTelemetry Operator'ü kurar. Collector için X-Ray ve CloudWatch yazma yetkili bir ServiceAccount oluşturun:

```bash
eksctl create iamserviceaccount --name adot-collector --namespace novashop --cluster novashop-eks --region us-east-1 --attach-policy-arn arn:aws:iam::aws:policy/AWSXrayWriteOnlyAccess --attach-policy-arn arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy --approve
```

```bash
cat deploy/eks/adot-collector.yaml
```

```bash
kubectl apply -f deploy/eks/adot-collector.yaml
```

```bash
kubectl rollout status daemonset/adot-collector-collector -n novashop
```

İkinci bir terminalde Collector'ın OTLP portunu açın:

```bash
kubectl port-forward -n novashop svc/adot-collector-collector 4318:4318
```

NovaShop image'ları bu kurulumda trace göndermez. Yolu denemek için ilk terminalde bir test trace'i hazırlayın:

```bash
TRACE_ID=$(printf "%08x" $(date +%s))$(openssl rand -hex 12)
```

```bash
NOW=$(date +%s)
```

```bash
cat > trace.json << EOF
{"resourceSpans":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":"novashop-test"}}]},"scopeSpans":[{"spans":[{"traceId":"${TRACE_ID}","spanId":"1111111111111111","name":"test-istegi","kind":2,"startTimeUnixNano":"${NOW}000000000","endTimeUnixNano":"${NOW}500000000"}]}]}]}
EOF
```

Trace'i Collector'a gönderin:

```bash
curl -s -X POST http://localhost:4318/v1/traces -H "Content-Type: application/json" -d @trace.json
```
*Beklenen çıktı:* `{"partialSuccess":{}}`

Bir dakika kadar sonra trace'i X-Ray'den okuyun. Liste boşsa komutu yeniden çalıştırın:

```bash
aws xray batch-get-traces --trace-ids "1-${TRACE_ID:0:8}-${TRACE_ID:8}" --region us-east-1 --query "Traces[].Id"
```
*Beklenen çıktı:* `1-...` ile başlayan trace kimliği. İkinci terminaldeki `port-forward` komutunu `Ctrl+C` ile durdurun.

---

#### 6. Horizontal Pod Autoscaler (HPA)

UI servisini CPU kullanımına göre 2–6 replika arasında ölçekleyin:

```bash
kubectl autoscale deployment novashop-ui -n novashop --cpu=50% --min=2 --max=6
```

```bash
kubectl wait --for=condition=ScalingActive --timeout=180s hpa/novashop-ui -n novashop
```

```bash
kubectl get hpa -n novashop
```
*Beklenen çıktı:* `MINPODS 2`, `MAXPODS 6` ve CPU yüzdesi.

```bash
kubectl rollout status deployment/novashop-ui -n novashop
```

---

#### 7. Güvenilirlik ve Kurtarma Testi (Pod Eviction & Drain)

Bir node bakıma alındığında Pod'ların diğer node'a taşındığını test edin.

İlk node'un adını alın:

```bash
NODE_NAME=$(kubectl get nodes -l eks.amazonaws.com/nodegroup=novashop-workers -o jsonpath="{.items[0].metadata.name}")
```

Node'u boşaltın:

```bash
kubectl drain $NODE_NAME --ignore-daemonsets --delete-emptydir-data
```

```bash
kubectl wait --for=condition=available --timeout=300s deployment --all -n novashop
```

```bash
kubectl get pods -n novashop -o wide
```
*Beklenen çıktı:* Deployment Pod'larının tamamı diğer node'da `Running`. `adot-collector` DaemonSet Pod'u iki node'da da kalır. Tek replikalı servisler taşınırken kısa süre erişilemez.

Node'u yeniden kullanıma açın:

```bash
kubectl uncordon $NODE_NAME
```

---

#### 8. Otomatik Laboratuvar Doğrulama Betiğini Çalıştırma

```bash
bash scripts/verify/verify-lab-13.sh novashop-eks us-east-1
```
*Beklenen çıktı:*
```text
=== [LAB-13] Amazon EKS Doğrulama Başlatılıyor (novashop-eks / us-east-1) ===
✅ EKS kümesi aktif durumda: novashop-eks
✅ IRSA IAM Rol anotasyonu bulundu: arn:aws:iam::...
=== [LAB-13] Amazon EKS Doğrulama Tamamlandı ===
```

---

### Troubleshooting

#### Senaryo 1: `eksctl create cluster` CloudFormation Rollback Hatası
- **Belirti:** Küme kurulurken `ResourceCreationCancelled` veya `CREATE_FAILED` hatası.
- **Muhtemel Neden:** AWS hesabında VPC veya Elastic IP (EIP) limitinin dolmuş olması.
- **Güvenli Çözüm:** Kullanılmayan eski VPC ve EIP kaynaklarını temizleyin: `aws ec2 describe-vpcs`.

#### Senaryo 2: IRSA Pod İçinde AWS Kimliğini Doğrulayamıyor
- **Belirti:** Pod loglarında `AccessDenied: User is not authorized to perform sts:AssumeRoleWithWebIdentity`.
- **Teşhis:** `kubectl get sa novashop-catalog-sa -n novashop -o yaml | grep "eks.amazonaws.com/role-arn"`.
- **Güvenli Çözüm:** ServiceAccount açıklamasındaki (annotation) IAM rol ARN değerinin doğruluğunu kontrol edin.

---

### Güvenlik Notu

1. **Private API Endpoint:**
   - EKS API Server erişimi dış internete tamamen açık tutulmamalı; yalnızca şirket içi VPN veya yetkili istemci IP'si ile sınırlandırılmalıdır (`publicAccessCIDRs`).
2. **Konteyner İzolasyonu:**
   - Pod'lar AWS metadata servisine (`http://169.254.169.254`) doğrudan erişemez; yetkiler yalnızca IRSA üzerinden sağlanır.

---

### Cleanup / Rollback (Zorunlu ve Acil)

> [!CAUTION]
> Faturanıza gereksiz maliyet yansımaması için lab bitiminde aşağıdaki komutları derhal çalıştırın.

Argo CD uygulamasını silin:

```bash
kubectl delete application novashop-eks-app -n argocd
```

Kümeyi, node group'u, VPC'yi, IRSA rollerini ve OIDC sağlayıcısını silin (yaklaşık 15 dakika):

```bash
eksctl delete cluster -f eks-cluster.yaml --disable-nodegroup-eviction --wait
```

Kalan CloudFormation stack'i olmadığını kontrol edin:

```bash
aws cloudformation list-stacks --region us-east-1 --stack-status-filter CREATE_COMPLETE UPDATE_COMPLETE DELETE_FAILED --query 'StackSummaries[?contains(StackName, `novashop-eks`)].StackName' --output text
```
*Beklenen çıktı:* Boş.

Labda oluşturduğunuz dosyaları silin:

```bash
rm eks-cluster.yaml trace.json
```
