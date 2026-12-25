# LAB-14-ECS-FARGATE — Amazon ECS Fargate: Serverless Konteyner, ALB, Terraform IaC, GitHub Actions ve CloudWatch Monitoring

| Seviye | Profil / Araçlar | Açık Portlar |
|---|---|---|
| İleri | AWS ECS Fargate, ALB, Terraform, GitHub Actions, CloudWatch | 80 (ALB) |

---

### Amaç

NovaShop mikroservislerini sunucusuz (Serverless) konteyner altyapısı olan **Amazon ECS Fargate** üzerinde çalıştırmak; altyapıyı **Terraform IaC** ile modüler olarak kurmak, ön yüze **Application Load Balancer (ALB)** ile yüksek erişilebilirlik sağlamak, **GitHub Actions** ile task definition dosyalarını doğrulamak ve **CloudWatch Container Insights** ile sistem metriklerini izleyip doğrulamak.

---

### Kazanımlar

- Sunucu veya sanal makine (EC2) yönetimi gerektirmeyen **Serverless Container (AWS Fargate)** çalışma mantığını kavramak.
- ECS bileşenlerini (**Cluster, Task Definition, Service, Task**) uçtan uca yapılandırmak.
- **Application Load Balancer (ALB)** ve **Target Group** ile HTTP trafiğini Fargate görevlerine yük dengelemek.
- Spring Boot Actuator `/actuator/health` endpoint'ini ALB sağlık kontrolü ile entegre etmek.
- **Terraform IaC** modülleri ile ECS Fargate, ALB ve CloudWatch bileşenlerini kodla yönetmek.
- **CloudWatch Container Insights** ve `awslogs` sürücüsü ile CPU/Bellek metriklerini ve dağıtık logları izlemek.
- **GitHub Actions** iş akışıyla ECS task definition dosyalarını doğrulamak.

---

### Ön koşullar

> [!NOTE]
> Bu laboratuvar AWS Cloud ortamı kullanır. Yerel Kind veya Docker platformlarımız maliyetsiz çalışırken, bu lab için geçerli bir AWS hesabı ve IAM erişim yetkisi gerekmektedir.

- **Önceki Lablar:** [LAB-01](../LAB-01/README.md) ve [LAB-03](../LAB-03/README.md) tamamlanmış olmalıdır. Terraform komutlarını ilk kez kullanacaksanız önce [LAB-02](../LAB-02/README.md) 2. bölümüne bakın.
- **AWS Hesabı:** ECS, ALB, CloudWatch ve ECR izinlerine sahip AWS IAM kimliği.
- **Yüklü Araçlar:** AWS CLI v2, Terraform v1.5+, `curl`, `jq`, Git.

---

### Mimari

```mermaid
graph TD
    User([Müşteri / Tarayıcı]) -->|HTTP :80| ALB[Application Load Balancer<br/>novashop-alb]

    subgraph AWS VPC 10.0.0.0/16
        subgraph Public Subnets
            ALB -->|Target Group :8080<br/>Health: /actuator/health| TG[ALB Target Group<br/>novashop-ecs-ui-tg]
        end

        subgraph ECS_Subnets [Public Subnets - 2 AZ]
            subgraph Amazon ECS Cluster: novashop-ecs-cluster
                TG --> Task1[Fargate Task 1: novashop-ui<br/>0.5 vCPU / 1 GB RAM<br/>USER appuser:1000]
                TG --> Task2[Fargate Task 2: novashop-ui<br/>0.5 vCPU / 1 GB RAM<br/>USER appuser:1000]
            end
        end
    end

    subgraph AWS Observability
        Task1 -->|awslogs| CWL[CloudWatch Logs: /ecs/novashop-ui]
        Task2 -->|awslogs| CWL
        Task1 -.->|Metrics| CWI[CloudWatch Container Insights]
    end
```

---

### Kullanılan placeholder'lar

| Placeholder | Anlamı | Örnek Biçim |
|---|---|---|
| `<AWS_REGION>` | Dağıtımın yapılacağı AWS bölgesi | `us-east-1` |
| `<ALB_DNS_NAME>` | ALB'nin genel etki alanı adı | `novashop-alb-123456.us-east-1.elb.amazonaws.com` |
| `<AWS_ACCOUNT_ID>` | 12 haneli AWS hesap numarası | `123456789012` |

---

### Adımlar

#### 1. Terraform ile ECS Fargate ve ALB Altyapısını Başlatma

Bu labın Terraform kodu repodaki `terraform/` dizinindedir; başka bir labdan kalan state ya da kaynak gerekmez. Dizine geçin:

```bash
cd ~/novashop/terraform
```

Terraform sağlayıcılarını indirin:

```bash
terraform init
```

ECS servisini ve bağlı olduğu kaynakları planlayın:

```bash
terraform plan -target=aws_ecs_service.ui -out=ecsplan
```

Planı uygulayın:

```bash
terraform apply ecsplan
```
*Açıklama:* VPC, ALB, güvenlik grupları, CloudWatch log grubu, ECS task definition ve 2 replikalı Fargate servisi oluşturulur. `-target` kullanıldığı için Terraform "Resource targeting is in effect" uyarısı verir; bu beklenen bir uyarıdır.  
*Beklenen çıktı:*
```text
Apply complete! Resources: 18 added, 0 changed, 0 destroyed.

Outputs:
alb_dns_name = "novashop-alb-xxxxxx.us-east-1.elb.amazonaws.com"
ecs_cluster_name = "novashop-ecs-cluster"
ecs_service_name = "novashop-ui-service"
vpc_id = "vpc-xxxxxxxx"
```

Görevlerin hazır olmasını bekleyin (birkaç dakika sürebilir):

```bash
aws ecs wait services-stable --cluster novashop-ecs-cluster --services novashop-ui-service --region us-east-1
```

---

#### 2. ECS Task Definition ve Non-Root Güvenlik Standartlarını İnceleme

Proje köküne dönün:

```bash
cd ~/novashop
```

Repodaki görev tanımı örneğini (`deploy/ecs/task-definition-ui.json`) inceleyin; 1. adımda kurulan görev tanımı `terraform/ecs.tf` içindedir ve aynı image, kullanıcı ve portu kullanır:

```bash
cat deploy/ecs/task-definition-ui.json | jq '.containerDefinitions[0] | {name, image, user, portMappings}'
```
*Beklenen çıktı:*
```json
{
  "name": "ui",
  "image": "public.ecr.aws/aws-containers/retail-store-sample-ui:1.6.3",
  "user": "appuser",
  "portMappings": [
    {
      "containerPort": 8080,
      "hostPort": 8080,
      "protocol": "tcp"
    }
  ]
}
```
*Açıklama:* Container'ın `user: "appuser"` (UID 1000) ile non-root çalıştığı ve 8080 portunu açtığı görülür.

---

#### 3. ALB ve Target Group Sağlık Durumunu Doğrulama

Fargate görevlerinin ALB arkasında sağlıklı (`healthy`) duruma geçtiğini teyit edin:

ALB adresini değişkene alın:

```bash
ALB_DNS=$(terraform -chdir=terraform output -raw alb_dns_name)
```

Target group adresini değişkene alın:

```bash
TG_ARN=$(aws elbv2 describe-target-groups --names novashop-ecs-ui-tg --region us-east-1 --query "TargetGroups[0].TargetGroupArn" --output text)
```

Bütün hedefler `healthy` olana kadar bekleyin. Servis kararlı görünse de uygulama henüz açılıyor olabilir; beklemeden istek atarsanız `502 Bad Gateway` alabilirsiniz:

```bash
aws elbv2 wait target-in-service --target-group-arn "$TG_ARN" --region us-east-1
```

Hedeflerin durumunu listeleyin:

```bash
aws elbv2 describe-target-health --target-group-arn "$TG_ARN" --region us-east-1 --query "TargetHealthDescriptions[].TargetHealth.State" --output text
```
*Beklenen çıktı:* `healthy healthy`

Spring Boot Actuator sağlık kontrolünü çağırın:

```bash
curl -s "http://${ALB_DNS}/actuator/health"
```
*Beklenen çıktı:*
```json
{"status":"UP"}
```

Mağaza sayfasının başlığını kontrol edin:

```bash
curl -s "http://${ALB_DNS}/home" | grep -o "<title>[^<]*</title>"
```
*Beklenen çıktı:*
```text
<title>Demo Store</title>
```

Aynı adresi tarayıcıda `http://<ALB_DNS_NAME>/home` olarak da açabilirsiniz.

---

#### 4. CloudWatch Logs ve Container Insights İzleme

Container'ların çıktısını ve metriklerini AWS CLI ile sorgulayın.

İlk log akışının adını listeleyin:

```bash
aws logs describe-log-streams --log-group-name "/ecs/novashop-ui" --region us-east-1 --query "logStreams[0].logStreamName" --output text
```

Akış adını değişkene alın:

```bash
STREAM_NAME=$(aws logs describe-log-streams --log-group-name "/ecs/novashop-ui" --region us-east-1 --query "logStreams[0].logStreamName" --output text)
```

Bu akıştan 5 log satırı okuyun:

```bash
aws logs get-log-events --log-group-name "/ecs/novashop-ui" --log-stream-name "$STREAM_NAME" --region us-east-1 --limit 5
```

Container Insights metrik adlarını listeleyin (metrikler birkaç dakika sonra görünür):

```bash
aws cloudwatch list-metrics --namespace ECS/ContainerInsights --region us-east-1 --dimensions Name=ClusterName,Value=novashop-ecs-cluster --query "Metrics[].MetricName" --output text
```
*Beklenen çıktı:* `CpuUtilized`, `MemoryUtilized`, `RunningTaskCount` gibi metrik adları.

---

#### 5. GitHub Actions ile Task Definition Doğrulama

`novashop-ecs-ci.yml` iş akışı `archive/github-actions/` klasöründe durur. GitHub yalnız `.github/workflows/` altındakileri çalıştırdığı için dosyayı oraya kopyalayın:

```bash
cp archive/github-actions/novashop-ecs-ci.yml .github/workflows/
```

```bash
git add .github/workflows/novashop-ecs-ci.yml
```

```bash
git commit -m "ci: ECS iş akışını etkinleştir"
```

Kendi GitHub reponuza gönderin:

```bash
git push origin main
```

GitHub **Actions** sayfasında **NovaShop Amazon ECS Fargate CI/CD** akışını izleyin. Akış task definition JSON dosyalarını doğrular; dağıtım adımı simülasyondur, ECS servisini güncellemez. `AWS_ROLE_ARN` secret'ı tanımlı değilse AWS kimlik adımı birkaç kez dener ve hata yazar; akış yine de devam eder ve yaklaşık 1,5 dakikada yeşil biter.

---

#### 6. Otomatik Laboratuvar Doğrulama Betiğini Çalıştırma

Tüm ECS altyapınızı, Task Definition sözdizimini ve ALB erişilebilirliğini otomatik test betiği ile denetleyin:

```bash
bash scripts/verify/verify-lab-14.sh "$ALB_DNS"
```
*Beklenen çıktı:*
```text
=== [LAB-14] Amazon ECS Fargate ve ALB Doğrulama Başlatılıyor ===
1. Terraform ECS Fargate modül yapısı denetleniyor...
✅ Terraform ECS Fargate, ALB ve Container Insights tanımları doğrulandı.
2. ECS Task Definition JSON dosyaları kontrol ediliyor...
✅ Task Definition JSON geçerli: task-definition-catalog.json
✅ Task Definition JSON geçerli: task-definition-ui.json
✅ GitHub Actions ECS CI/CD iş akışı mevcut (.github/workflows/novashop-ecs-ci.yml).
4. Canlı ALB sağlık kontrolü test ediliyor (<ALB_DNS_NAME>)...
✅ ALB üzerinden Actuator sağlık kontrolü başarılı (HTTP 200 OK).
5. AWS CLI üzerinden ECS kümesi sorgulanıyor...
✅ Amazon ECS kümesi aktif: novashop-ecs-cluster
=== [LAB-14] Amazon ECS Fargate Doğrulaması Başarılı (PASS) ===
```

---

### Troubleshooting

#### Senaryo 1: ECS Task Sürekli `STOPPED` Durumuna Geçiyor (`TaskFailedToStart`)
- **Belirti:** Görev başlatılıyor ancak birkaç saniye içinde duruyor; hata mesajı `CannotPullContainerError` veya `ResourceInitializationError`.
- **Muhtemel Neden:** Fargate görevinin internete çıkıp imajı çekememesi (Subnet'te Route to IGW veya NAT eksikliği) veya `executionRoleArn` yetersizliği.
- **Güvenli Çözüm:** `assign_public_ip = true` ayarının public subnet üzerinde yapıldığından ve `AmazonECSTaskExecutionRolePolicy` rolünün ekli olduğundan emin olun.

#### Senaryo 2: ALB Target Group Durumu `unhealthy` (HTTP 502 / 504)
- **Belirti:** ALB DNS adresine istek atıldığında `502 Bad Gateway` dönüyor ve target group'ta hedefler `unhealthy` görünüyor.
- **Teşhis:** `aws elbv2 describe-target-health --target-group-arn "$TG_ARN" --region us-east-1` (`TG_ARN` 3. adımda tanımlanır).
- **Güvenli Çözüm:** ECS servis güvenlik grubunun (`novashop-ecs-service-sg`), ALB güvenlik grubundan (`novashop-alb-sg`) gelen 8080 portuna izin verdiğini doğrulayın.

---

### Güvenlik Notu

1. **En Az Ayrıcalık (Least Privilege):**
   - ECS Task Execution Rolü yalnızca imaj çekme (`ecr:GetDownloadUrlForLayer`) ve log yazma (`logs:PutLogEvents`) yetkilerine sahip olmalıdır.
2. **Konteyner İçi İzolasyon:**
   - Görevler `root` yerine `appuser` (UID 1000) ile çalıştırılır; ana makineye root erişimi mümkün değildir.

---

### Pratik Uygulama Görevi

`terraform/ecs.tf` içinde `desired_count` değerini `3` yapın:

```bash
sed -i "s/desired_count   = 2/desired_count   = 3/" ~/novashop/terraform/ecs.tf
```

Değişikliği yalnız ECS servisi hedefiyle uygulayın:

```bash
terraform -chdir=$HOME/novashop/terraform apply -target=aws_ecs_service.ui -auto-approve
```

Servisin kararlı hale gelmesini bekleyin:

```bash
aws ecs wait services-stable --cluster novashop-ecs-cluster --services novashop-ui-service --region us-east-1
```

Çalışan görev sayısını kontrol edin:

```bash
aws ecs list-tasks --cluster novashop-ecs-cluster --region us-east-1 --query "length(taskArns)"
```
*Beklenen çıktı:* `3`

---

### Cleanup / Rollback

Lab bittiğinde AWS faturasını durdurmak için oluşturulan kaynakları silin.

```bash
cd ~/novashop/terraform
```

```bash
terraform destroy -auto-approve
```
*Beklenen çıktı:* `Destroy complete!`. ECS servisinin silinmesi 5–10 dakika sürebilir. Komutu `-target` olmadan çalıştırın; `-target=aws_ecs_service.ui` yalnız servisi siler, ALB ve VPC ücret yazmaya devam eder.

Container Insights log grubunu Terraform değil AWS oluşturur; ayrıca silin:

```bash
aws logs delete-log-group --log-group-name /aws/ecs/containerinsights/novashop-ecs-cluster/performance --region us-east-1
```

Birkaç dakika sonra grubun kalmadığını kontrol edin. Son metrikler gecikmeli yazıldığında grup yeniden oluşur:

```bash
aws logs describe-log-groups --log-group-name-prefix /aws/ecs/containerinsights/novashop-ecs-cluster --region us-east-1 --query "logGroups[].logGroupName" --output text
```
*Beklenen çıktı:* boş. Grubun adı görünürse silme komutunu yeniden çalıştırın.

Pratik görevde değiştirdiğiniz replika sayısını geri alın:

```bash
sed -i "s/desired_count   = 3/desired_count   = 2/" ecs.tf
```
