# LAB-15 — Terraform ile EKS, ALB, Monitoring (ELK ve Prometheus) ve GitHub Actions

| Profil / Araçlar | Açık Portlar |
|---|---|
| GitHub Actions, Terraform, AWS EKS 1.37 (4 adet `t3.medium` node), ECR, ALB, Helm, Prometheus 3.17, Grafana 13.4, Elasticsearch ve Kibana 9.6, Fluent Bit 5.2 | ALB üzerinde 80 (HTTP) ve 443 (HTTPS, alan adı kullanırsanız) |

---

## Amaç

- EKS cluster'ını GitHub Actions içinden Terraform ile kurmak; state'i S3'te tutmak.
- NovaShop'u ECR ve Helm ile cluster'a dağıtıp tek bir ALB üzerinden yayınlamak.
- Prometheus, Grafana, Elasticsearch ve Kibana'yı kurup metrikleri ve log'ları incelemek.
- Bütün ortamı tek bir workflow ile silmek.

---

## Ön Koşullar

- [LAB-05](../LAB-05/README.md) tamamlanmış olmalı: secret, variable ekleme ve workflow çalıştırma adımları orada görüntülerle anlatılır.
- `~/novashop` klasörünüz kendi GitHub reponuza bağlı olmalı ve **Actions** sekmesi açık olmalı.
- VPC, EKS, EC2, ECR, IAM ve S3 kaynağı oluşturabilen bir IAM kullanıcısının uzun süreli access key'i (`AKIA` ile başlar).
- Terminalde aynı IAM kullanıcısıyla ayarlanmış (`aws configure`) AWS CLI ve `kubectl`.
- Kendi alan adınız zorunlu değildir. Cloudflare'de yönettiğiniz bir alan adı varsa 5. adımla HTTPS adresleri de kurulur.

Bu lab AWS'de ücretli kaynak açar: EKS control plane, 4 node, NAT Gateway ve ALB. Lab bitince [Temizlik](#temizlik) bölümünü mutlaka uygulayın.

---

## Mimari ve Çalışma Modeli

Üç workflow birbirini izler. Siz yalnız ilkini `apply` ile başlatırsınız; her biri başarıyla bitince sıradaki kendiliğinden çalışır.

```mermaid
flowchart LR
    You([Siz]) -->|Run workflow: apply| W1[01 - EKS Altyapısı]
    W1 -->|başarılı| W2[02 - Uygulama Dağıtımı]
    W2 -->|başarılı| W3[03 - Monitoring ve Logging]
    W1 -->|state| S3[(S3 bucket)]
    W1 -->|Terraform| EKS[EKS cluster, VPC, ECR]
    W2 -->|image| ECR[(ECR)]
    W2 -->|Helm| EKS
    W3 -->|kubectl apply| EKS
    EKS --> ALB[ALB] --> User([Tarayıcı])
```

| Workflow | Ne yapar |
|---|---|
| **01 - EKS Altyapısı (Terraform)** | VPC, EKS, node group, ECR ve AWS Load Balancer Controller'ı kurar |
| **02 - NovaShop EKS Uygulama Dağıtımı** | `src/ui` testlerini çalıştırır, image'ı ECR'a gönderir, beş servisi `novashop` namespace'ine kurar |
| **03 - Monitoring & Logging Dağıtımı** | `monitoring` ve `logging` namespace'lerini kurar; alan adı varsa DNS kayıtlarını yazar |

### Kurulan altyapı

`apply` bittiğinde AWS hesabınızda, `us-east-1` bölgesinde şu yapı çalışır:

```mermaid
flowchart TB
    User([Tarayıcı]) -->|HTTP 80 / HTTPS 443| ALB
    GH[GitHub Actions runner] -->|kubectl, Helm| API[EKS control plane<br/>Kubernetes 1.37]
    GH -->|docker push| ECR[(ECR<br/>novashop-ui)]
    GH -->|terraform state| S3[(S3 bucket)]

    subgraph VPC["VPC 10.42.0.0/16"]
        IGW[Internet Gateway]
        subgraph PUB["2 public subnet, 2 availability zone"]
            ALB[Application Load Balancer]
            NAT[NAT Gateway]
        end
        subgraph PRIV["2 private subnet, 2 availability zone"]
            subgraph NODES["Node group: 4 adet t3.medium EC2"]
                NS1["novashop namespace<br/>ui, catalog, cart, checkout, orders"]
                NS2["monitoring namespace<br/>Prometheus, Grafana"]
                NS3["logging namespace<br/>Fluent Bit, Elasticsearch, Kibana, Logstash"]
                NS4["kube-system namespace<br/>AWS Load Balancer Controller, CoreDNS"]
            end
        end
    end

    ALB --> NS1
    ALB --> NS2
    ALB --> NS3
    API --- NODES
    NODES -->|internete çıkış| NAT --> IGW
    NODES -->|image pull| ECR
```

| Parça | Ne işe yarar |
|---|---|
| VPC ve subnet'ler | Ağ. ALB public subnet'te, node'lar internetten doğrudan erişilemeyen private subnet'te durur |
| NAT Gateway | Private subnet'teki node'ların image indirmek için internete çıkmasını sağlar |
| EKS control plane | Kubernetes API'si; AWS yönetir |
| Node group | Pod'ların çalıştığı 4 EC2 sunucusu |
| ALB | Tek adresten gelen istekleri doğru servise yönlendirir; Ingress'lere bakıp AWS Load Balancer Controller açar |
| ECR | `ui` image'ının özel registry'si |
| S3 bucket | Terraform state dosyası |

### Terraform kodları ve diğer dosyalar

Terraform kodlarını siz yazmazsınız; hepsi repodadır. Workflow bunları GitHub'ın geçici sunucusunda (runner) çalıştırır, bilgisayarınıza Terraform kurmanız gerekmez.

| Dosya | İçinde ne var | Kim kullanır |
|---|---|---|
| [infra/terraform/main.tf](../../infra/terraform/main.tf) | VPC, EKS, node group, ECR ve ALB controller'ın IAM rolü | 01 |
| [infra/terraform/variables.tf](../../infra/terraform/variables.tf) | Bölge, Kubernetes sürümü (`1.37`), node tipi (`t3.medium`) | 01 |
| [infra/terraform/versions.tf](../../infra/terraform/versions.tf) | Provider sürümleri ve S3 backend | 01 |
| [infra/terraform/outputs.tf](../../infra/terraform/outputs.tf) | Cluster adı, VPC ID, ECR adresi | 01 |
| [.github/workflows/infra-eks.yml](../../.github/workflows/infra-eks.yml) | `terraform init`, `plan`, `apply`, `destroy` adımları | 01 |
| [.github/workflows/deploy-eks.yml](../../.github/workflows/deploy-eks.yml) | Test, image build, ECR push, Helm | 02 |
| [charts/novashop](../../charts/novashop) | Beş servisin Helm chart'ı; EKS ayarları `values-eks.yaml` | 02 |
| [.github/workflows/monitoring-eks.yml](../../.github/workflows/monitoring-eks.yml) | Monitoring kurulumu ve DNS | 03 |
| [infra/monitoring](../../infra/monitoring) | Prometheus, Grafana, Elasticsearch, Kibana YAML'ları | 03 |

### GitHub'da tanımlanacaklar

Workflow'lar aşağıdaki değerleri GitHub'dan okur. Nasıl ekleneceği 2–5. adımlarda gösterilir.

| Tür | Ad | Zorunlu mu | Nerede kullanılır |
|---|---|---|---|
| Secret | `AWS_ACCESS_KEY_ID` | Evet | AWS'ye giriş (01, 02, 03) |
| Secret | `AWS_SECRET_ACCESS_KEY` | Evet | AWS'ye giriş (01, 02, 03) |
| Variable | `AWS_REGION` | Evet | Kaynakların açılacağı bölge |
| Variable | `EKS_CLUSTER_NAME` | Evet | 02 ve 03'ün bağlanacağı cluster |
| Variable | `TF_STATE_BUCKET` | Evet | `terraform init` komutunun state bucket'ı |
| Secret | `CLOUDFLARE_API_TOKEN` | Yalnız kendi alan adınız varsa | DNS kaydı ve sertifika doğrulaması |
| Secret | `CLOUDFLARE_ZONE_ID` | Yalnız kendi alan adınız varsa | DNS kaydı ve sertifika doğrulaması |
| Variable | `BASE_DOMAIN` | Yalnız kendi alan adınız varsa | `novashop1.<BASE_DOMAIN>` gibi adresler |

`eks-training` environment'ını sizin açmanız gerekmez; ilk `apply` çalışmasında GitHub kendisi oluşturur.

Fluent Bit her node'da çalışır ve container log'larını doğrudan Elasticsearch'e yazar. Logstash da kurulur, ama bu labda log'lar ondan geçmez.

---

## Adım Adım Uygulama Rehberi

### 1. Repoyu ve AWS hesabını kontrol edin

```bash
cd ~/novashop
```

```bash
git remote -v
```

Adreste kendi kullanıcı adınızı görmelisiniz: `https://github.com/<GITHUB_USERNAME>/novashop.git`.

Üç workflow'un repoda olduğunu görün:

```bash
ls .github/workflows/
```

`infra-eks.yml`, `deploy-eks.yml` ve `monitoring-eks.yml` listelenmelidir.

Terminalin hangi AWS kullanıcısıyla çalıştığına bakın:

```bash
aws sts get-caller-identity --query Arn --output text
```

GitHub'a gireceğiniz access key de **aynı kullanıcıya** ait olmalıdır. Cluster'a yönetici erişimini onu kuran kullanıcı alır; başka bir kullanıcıyla `kubectl` çalışmaz.

### 2. Terraform state bucket'ını oluşturun

Bu bucket, `infra/terraform/versions.tf` dosyasındaki `backend "s3" {}` satırının kullandığı yerdir. Terraform, neyi kurduğunu state dosyasında tutar. GitHub runner'ı her çalışmadan sonra silindiği için state S3'te durmalıdır. Bucket'ı workflow'dan **önce** siz oluşturursunuz.

Bucket adı bütün AWS'de benzersiz olmalıdır. Aşağıdaki komut adın sonuna AWS hesap numaranızı ekler. Yeni bir terminal açarsanız bu komutu yeniden çalıştırın:

```bash
TF_STATE_BUCKET=novashop-tf-state-$(aws sts get-caller-identity --query Account --output text)
```

```bash
aws s3api create-bucket --bucket $TF_STATE_BUCKET --region us-east-1
```

Yanlışlıkla bozulan state'e dönebilmek için sürümlemeyi açın:

```bash
aws s3api put-bucket-versioning --bucket $TF_STATE_BUCKET --versioning-configuration Status=Enabled
```

Bucket'ın dışarıya kapalı olduğunu kontrol edin:

```bash
aws s3api get-public-access-block --bucket $TF_STATE_BUCKET
```

Dört değer de `true` olmalıdır.

Bucket adını ekrana yazdırın ve kopyalayın; 4. adımda kullanacaksınız:

```bash
echo $TF_STATE_BUCKET
```

### 3. Secret'ları ekleyin

Reponuzda **Settings > Secrets and variables > Actions** sayfasını açın ve **New repository secret** düğmesiyle şu iki secret'ı ekleyin. LAB-05'te eklediyseniz ve anahtar hâlâ geçerliyse yeniden eklemeyin.

| Name | Secret alanına yapıştıracağınız değer |
|---|---|
| `AWS_ACCESS_KEY_ID` | IAM access key (`AKIA...`) |
| `AWS_SECRET_ACCESS_KEY` | Aynı anahtarın secret access key'i |

![Repository secrets listesi](images/01-secret-listesi.png)

Çerçevedeki ilk iki secret zorunludur. Cloudflare secret'ları yalnız 5. adım içindir; listede başka labların secret'ları da bulunabilir.

### 4. Variable'ları ekleyin

Aynı sayfanın **Variables** sekmesinde **New repository variable** düğmesiyle şu üç variable'ı ekleyin:

| Name | Value |
|---|---|
| `AWS_REGION` | `us-east-1` |
| `EKS_CLUSTER_NAME` | `novashop-training` |
| `TF_STATE_BUCKET` | 2. adımda kopyaladığınız bucket adı |

![Variables sekmesi ve gereken variable'lar](images/02-variable-listesi.png)

`EKS_CLUSTER_NAME` değerini değiştirmeyin; Terraform cluster'ı bu adla kurar. `BASE_DOMAIN` yalnız 5. adımda gerekir.

### 5. İsteğe bağlı: kendi alan adınızı bağlayın

Cloudflare'de yönettiğiniz bir alan adı yoksa bu adımı atlayın. Mağaza ALB adresinden, izleme araçları `kubectl port-forward` ile açılır.

<details><summary><strong>İsteğe bağlı: Cloudflare token'ı, Zone ID ve BASE_DOMAIN</strong></summary>

1. [dash.cloudflare.com](https://dash.cloudflare.com/) adresinde alan adınızı açın. Genel bakış sayfasındaki **Zone ID** değerini kopyalayın.
2. [dash.cloudflare.com/profile/api-tokens](https://dash.cloudflare.com/profile/api-tokens) sayfasında **Create Token** düğmesine basın.
3. **Edit zone DNS** şablonunda **Use template** düğmesine basın.
4. **Zone Resources** alanında yalnız kendi alan adınızı seçin.
5. **Continue to summary** ve **Create Token** düğmelerine basın. Token bir kez gösterilir; kopyalayın.

GitHub'da iki secret ekleyin:

| Name | Secret |
|---|---|
| `CLOUDFLARE_API_TOKEN` | Kopyaladığınız token |
| `CLOUDFLARE_ZONE_ID` | Zone ID |

Bir de variable ekleyin:

| Name | Value |
|---|---|
| `BASE_DOMAIN` | Alan adınız, örneğin `ornek.com` |

Workflow bu alan adında `novashop1`, `elk1`, `grafana1` ve `prometheus1` kayıtlarını ve bir sertifika doğrulama kaydını yazar. Bu dört ad başka bir iş için kullanılıyorsa **üzerine yazılır**; önce kontrol edin.

</details>

### 6. Terraform kodlarına bakın ve planı görün

Workflow'un kuracağı kaynakları kodda görün:

```bash
cat infra/terraform/main.tf
```

Dosyada `module "vpc"` ağı, `module "eks"` cluster'ı ve node group'u, `aws_ecr_repository` image registry'sini tanımlar.

```bash
cat infra/terraform/variables.tf
```

Kubernetes sürümü ve node tipi buradaki `default` değerlerinden gelir. Lab için değiştirmeniz gerekmez.

Workflow'un Terraform'u hangi komutlarla çalıştırdığını görün:

```bash
grep -n "terraform" .github/workflows/infra-eks.yml
```

`terraform init` satırındaki `vars.TF_STATE_BUCKET`, 4. adımda eklediğiniz variable'dır.

`plan` hiçbir kaynak açmaz; neyin kurulacağını ve ayarların doğru olduğunu gösterir.

1. **Actions** `(1)` sekmesini açın.
2. Soldan **01 - EKS Altyapısı (Terraform)** `(2)` workflow'unu seçin.
3. **Run workflow** `(3)` düğmesine basın.
4. İşlem `(4)` alanında `plan` kalsın ve yeşil **Run workflow** `(5)` düğmesine basın.

![Plan çalıştırma formu](images/03-plan-formu.png)

Sayfayı yenileyip en üstteki çalışmayı açın. **Status** `(2)` alanında `Success` yazmalıdır:

![Başarılı plan çalışması](images/04-plan-sonuc.png)

**Terraform plan** `(1)` job'ına, ardından aynı adlı adıma tıklayın. Log'un sonunda `Plan: 65 to add, 0 to change, 0 to destroy.` satırını görmelisiniz.

Hata alırsanız [Sorun Giderme](#sorun-giderme) tablosuna bakın.

### 7. Ortamı kurun

Aynı formu yeniden açın. Bu kez işlem `(1)` alanında `apply` seçin ve yeşil **Run workflow** `(2)` düğmesine basın.

![Apply çalıştırma formu](images/05-apply-formu.png)

Buradan sonra bir şeye basmanız gerekmez. **Actions** sayfasında 01 bitince 02, o bitince 03 başlar. En uzun bölüm EKS cluster'ının kurulmasıdır.

![Üç workflow'un sırayla tamamlanması](images/06-uc-workflow.png)

`plan` ve `destroy` çalıştırdığınızda listede 02 ve 03 gri **skipped** olarak görünür; bu normaldir.

### 8. Cluster'a terminalden bağlanın

```bash
aws eks update-kubeconfig --region us-east-1 --name novashop-training
```

```bash
kubectl get nodes
```

Dört node `Ready` ve sürümleri `v1.37` ile başlıyor olmalıdır.

```bash
kubectl get pods -n novashop
```

`ui`, `catalog`, `cart`, `checkout` ve `orders` pod'ları `Running` olmalıdır.

```bash
kubectl get pods -n monitoring
```

```bash
kubectl get pods -n logging
```

`monitoring` içinde Prometheus ve Grafana; `logging` içinde Elasticsearch, Kibana, Logstash ve her node için bir Fluent Bit pod'u `Running` olmalıdır.

### 9. Mağazayı açın

ALB (AWS'nin yük dengeleyicisi) adresini alın:

```bash
ALB=$(kubectl get ingress novashop-ingress -n novashop -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
```

```bash
curl -s http://$ALB/actuator/health
```

Yanıtta `"status":"UP"` yazmalıdır. Tarayıcıda açacağınız adresi yazdırın:

```bash
echo http://$ALB
```

5. adımı yaptıysanız mağaza `https://novashop1.<BASE_DOMAIN>` adresinde de açılır. **03** çalışmasının özet sayfasında bütün bağlantılar listelenir.

![03 workflow'unun özetindeki bağlantılar](images/07-ozet-baglantilar.png)

![EKS üzerinde çalışan mağaza](images/08-magaza.png)

Grafana'da görecek veri oluşsun diye mağazada birkaç sayfa gezin: **Catalog**, bir ürün, **Add to Cart**, **Checkout**.

### 10. Grafana panellerini inceleyin

Alan adı kullanıyorsanız `https://grafana1.<BASE_DOMAIN>` adresini açın. Kullanmıyorsanız **ikinci bir terminalde** şu komutu çalıştırıp açık bırakın ve `http://localhost:3000` adresini açın:

```bash
kubectl port-forward -n monitoring svc/grafana 3000:80
```

Komutu uzak bir sunucuda çalıştırıyorsanız kendi bilgisayarınızdan o sunucuya `ssh -L 3000:localhost:3000 <KULLANICI>@<SUNUCU_IP>` ile bağlanın.

**Email or username** `(1)` alanına `admin`, **Password** `(2)` alanına `infra/monitoring/06-grafana.yaml` dosyasındaki `GF_SECURITY_ADMIN_PASSWORD` değerini yazıp **Log in** `(3)` düğmesine basın.

![Grafana giriş ekranı](images/09-grafana-giris.png)

Soldan **Dashboards** `(1)` sayfasını ve **NovaShop** `(2)` klasörünü açın. Üç panel hazır gelir.

![NovaShop klasöründeki hazır paneller](images/10-grafana-paneller.png)

| Panel | Ne gösterir |
|---|---|
| **Kubernetes — EKS Cluster & Node Metrics** | Node sayısı, toplam CPU ve RAM, node başına kullanım, aktif alarm sayısı |
| **Kubernetes — Pods & Containers Resource Metrics** | Seçtiğiniz namespace ve pod'un CPU, bellek ve ağ kullanımı |
| **NovaShop — Microservices RED & Business Overview** | İstek hızı, hata oranı, yanıt süresi ve sipariş sayıları |

**Kubernetes — EKS Cluster & Node Metrics** panelinde node sayısı `4` görünmelidir.

![Cluster ve node paneli](images/11-grafana-cluster.png)

### 11. Prometheus alarm kurallarına bakın

`https://prometheus1.<BASE_DOMAIN>/alerts` adresini açın ya da ikinci terminalde şu komutu çalıştırıp `http://localhost:9090/alerts` adresine gidin:

```bash
kubectl port-forward -n monitoring svc/prometheus 9090:9090
```

![Prometheus alarm kuralları](images/12-prometheus-alarmlar.png)

| Alarm | Ne zaman çalışır |
|---|---|
| `NodeHighCpuUsage` | Node CPU kullanımı 3 dakika boyunca %85'in üzerinde |
| `NodeHighMemoryUsage` | Node bellek kullanımı 3 dakika boyunca %85'in üzerinde |
| `KubeletScrapeDown` | Bir node'dan 2 dakika metrik gelmiyor |
| `ContainerHighMemoryUsage` | Container, bellek limitinin %90'ını aştı |
| `NovaShopServiceDown` | NovaShop pod'u 1 dakika metrik vermiyor |

Kurulum yeni bittiyse bazı alarmlar kısa süre **Pending** görünebilir. Hepsi yeşil (**Inactive**) olmalıdır.

### 12. Kibana'da log'ları arayın

`https://elk1.<BASE_DOMAIN>` adresini açın ya da ikinci terminalde şu komutu çalıştırıp `http://localhost:5601` adresine gidin:

```bash
kubectl port-forward -n logging svc/kibana 5601:5601
```

Sol menüden **Discover** sayfasını açın. Sayfa ES|QL sorgusuyla açılırsa sağ üstteki **Switch to Classic** düğmesine basın. **Data view** `(1)` alanında **Kubernetes Logs** seçili olmalıdır. Arama kutusuna `(2)` şunu yazıp Enter'a basın:

```text
kubernetes.namespace_name : "novashop"
```

Yalnız mağaza pod'larının log'ları listelenir.

![Kibana Discover sayfasında novashop log'ları](images/13-kibana-discover.png)

---

## Sorun Giderme

| Belirti | Neden | Çözüm |
|---|---|---|
| `Failed to get existing workspaces` ya da `NoSuchBucket` | `TF_STATE_BUCKET` yanlış ya da bucket oluşturulmamış | 2. adımı uygulayın, variable'ı bucket adıyla karşılaştırın |
| `The request signature we calculated does not match` | `AWS_SECRET_ACCESS_KEY` yanlış | Secret'ı yeniden yapıştırıp workflow'u çalıştırın |
| `Error acquiring the state lock` | Önceki çalışma yarıda kesilmiş | Başka çalışma olmadığından emin olun; bucket'taki `novashop/eks/terraform.tfstate.tflock` dosyasını silin |
| 02 ve 03 `skipped` | 01 `plan` ya da `destroy` ile çalıştırılmış | 7. adımdaki gibi `apply` ile çalıştırın |
| `kubectl` komutunda `Unauthorized` ya da `the server has asked for the client to provide credentials` | Terminaldeki IAM kullanıcısı, GitHub'daki anahtarın kullanıcısı değil | `aws configure` ile aynı anahtarı tanımlayın |
| `https://` adresleri hemen açılmıyor | DNS kaydı yeni yazılmış | Biraz bekleyin; o sırada ALB adresini kullanın |

Bir workflow yarıda kaldıysa nedeni düzeltip aynı işlemi yeniden çalıştırın. Terraform kurulmuş kaynakları state'ten bilir, baştan açmaz.

---

## Temizlik

Açık bıraktığınız `port-forward` komutlarını `Ctrl+C` ile kapatın.

**Actions > 01 - EKS Altyapısı (Terraform) > Run workflow** formunda işlem `(1)` alanında `destroy` seçin ve **Run workflow** `(2)` düğmesine basın. Workflow önce Ingress'leri ve ALB'yi, sonra cluster'ı, VPC'yi ve ECR'ı siler.

![Destroy çalıştırma formu](images/14-destroy-formu.png)

Çalışma yeşil bitince cluster kalmadığını kontrol edin:

```bash
aws eks list-clusters --region us-east-1
```

`"clusters": []` yazmalıdır.

```bash
aws ec2 describe-nat-gateways --region us-east-1 --filter "Name=state,Values=pending,available" --query "NatGateways[].NatGatewayId" --output text
```

```bash
aws elbv2 describe-load-balancers --region us-east-1 --query "LoadBalancers[?starts_with(LoadBalancerName,'k8s-novashop1')].LoadBalancerName" --output text
```

İki komutun çıktısı da boş olmalıdır. Destroy yarıda kaldıysa aynı workflow'u `destroy` ile yeniden çalıştırın; **state bucket'ını destroy başarıyla bitmeden silmeyin**.

Terminaldeki cluster kaydını kaldırın:

```bash
kubectl config delete-context $(kubectl config get-contexts -o name | grep novashop-training)
```

5. adımı yaptıysanız sertifikayı silin:

```bash
aws acm delete-certificate --region us-east-1 --certificate-arn $(aws acm list-certificates --region us-east-1 --query "CertificateSummaryList[?DomainName=='*.<BASE_DOMAIN>'].CertificateArn" --output text)
```

Cloudflare'de **DNS > Records** sayfasından `novashop1`, `elk1`, `grafana1`, `prometheus1` kayıtlarını ve `acm-validations.aws` adresini gösteren doğrulama kaydını silin. **API Tokens** sayfasında token'ı da silin.

State bucket'ında sürümleme açık olduğu için önce bütün sürümleri silin:

```bash
aws s3api delete-objects --bucket $TF_STATE_BUCKET --delete "$(aws s3api list-object-versions --bucket $TF_STATE_BUCKET --output json --query '{Objects: Versions[].{Key:Key,VersionId:VersionId}}')"
```

```bash
aws s3api delete-objects --bucket $TF_STATE_BUCKET --delete "$(aws s3api list-object-versions --bucket $TF_STATE_BUCKET --output json --query '{Objects: DeleteMarkers[].{Key:Key,VersionId:VersionId}}')"
```

```bash
aws s3api delete-bucket --bucket $TF_STATE_BUCKET --region us-east-1
```

GitHub'da **Settings > Secrets and variables > Actions** sayfasından bu lab için eklediğiniz secret ve variable'ları silin. AWS konsolunda IAM access key'i de silin ya da devre dışı bırakın.
