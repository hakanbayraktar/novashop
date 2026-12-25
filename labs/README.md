# NovaShop DevOps, Cloud & DevSecOps Labs

NovaShop e-ticaret platformu üzerinde adım adım uygulanan, kurumsal standartlara uygun uygulamalı laboratuvarlar serisi.

Tüm laboratuvarlar **Ubuntu sunucusu** üzerinde koşar ve iki erişim modelini (`Doğrudan IP:Port` ve `Kurumsal DNS+SSL`) destekler.

---

## Laboratuvar Yol Haritası (LAB-00 - LAB-15)

> [!NOTE]
> **Çalışma ve Ortam Kılavuzu:**
> - **Çekirdek Laboratuvarlar (`*` işaretli):** Platformun omurgasını oluşturan temel modüllerdir.
> - **Yerel Ortam Laboratuvarları (`LAB-00`, `LAB-01`, `LAB-03`, `LAB-06`, `LAB-07`, `LAB-08`, `LAB-09`, `LAB-10`, `LAB-11`):** Harici bulut hesabı gerektirmez; yerel Docker motoru, Kind Kubernetes kümesi ve sistem araçları üzerinde koşar.
> - **AWS Cloud Laboratuvarları (`LAB-02`, `LAB-04`, `LAB-05`, `LAB-12`, `LAB-13`, `LAB-14`, `LAB-15`):** Canlı AWS hesabı, IAM API anahtarları veya AWS kredisi gerektirir.
> - **Bellek ve Kaynak Yönetimi:** Sunucu kaynaklarını korumak için bağımlı olmayan profilleri tamamlandığında durdurunuz (`docker compose stop`). `LAB-11` (ELK) öncesinde önceki ağır servisleri kapatmanız önerilir.
> - **Port Eşleme Standardı:** NovaShop Storefront UI kurumsal platform matrisinde `19001` (App1 slotu) ve `8888` (yerel) portlarından yayınlanır; Kind üzerinde ise NodePort `30080` ile sunulur.

| No | Laboratuvar | Başlık | Yalnız bu labın öğrettiği | Rehber Bağlantısı |
| :---: | :--- | :--- | :--- | :--- |
| **00** | [LAB-00](LAB-00-PLATFORM-SETUP/README.md) | Platform Kurulumu | Sonraki lablarda kullanılan araçları kurmak: GitLab CE, Harbor, SonarQube, Jenkins, Nginx SSL | [LAB-00 Rehberi](LAB-00-PLATFORM-SETUP/README.md) |
| **01** | **[LAB-01*](LAB-01/README.md)** | Git ve GitHub | Branch, Pull Request ve merge conflict çözümü | [LAB-01 Rehberi](LAB-01/README.md) |
| **02** | [LAB-02](LAB-02/README.md) | AWS Temel Altyapı | VPC, EC2 ve private RDS'i önce konsoldan, sonra temel Terraform ile kurmak | [LAB-02 Rehberi](LAB-02/README.md) |
| **03** | **[LAB-03*](LAB-03/README.md)** | Docker ve Compose | Multi-stage Dockerfile, non-root image ve Compose yaşam döngüsü | [LAB-03 Rehberi](LAB-03/README.md) |
| **04** | [LAB-04](LAB-04/README.md) | AWS 3-Tier | EC2'ye elle Compose dağıtımı, private RDS bağlantısı, Nginx ve TLS | [LAB-04 Rehberi](LAB-04/README.md) |
| **05** | **[LAB-05*](LAB-05/README.md)** | GitHub Actions CI/CD | Otomatik dağıtım: test, Docker Hub'a push, EC2'ye deploy ve rollback | [LAB-05 Rehberi](LAB-05/README.md) |
| **06** | **[LAB-06*](LAB-06/README.md)** | Kubernetes ve Helm | Kind cluster, kubectl, probe'lar, Helm upgrade ve rollback | [LAB-06 Rehberi](LAB-06/README.md) |
| **07** | **[LAB-07*](LAB-07/README.md)** | Kurumsal CI/CD | GitLab CI ve Jenkins pipeline'ı; Harbor robot hesabı ve immutable tag | [LAB-07 Rehberi](LAB-07/README.md) |
| **08** | **[LAB-08*](LAB-08/README.md)** | DevSecOps | Güvenlik kapıları: SonarQube, Trivy, Gitleaks ve SBOM | [LAB-08 Rehberi](LAB-08/README.md) |
| **09** | **[LAB-09*](LAB-09/README.md)** | GitOps | Argo CD ile uzlaştırma, self-healing ve `git revert` ile geri alma (yerel Kind) | [LAB-09 Rehberi](LAB-09/README.md) |
| **10** | **[LAB-10*](LAB-10/README.md)** | İzleme | Metrik, alarm, SLO ve trace: Prometheus, Grafana, Alertmanager, OTel, Jaeger (yerelde) | [LAB-10 Rehberi](LAB-10/README.md) |
| **11** | **[LAB-11*](LAB-11/README.md)** | Merkezi Loglama | Log toplama ve arama: Fluent Bit, Elasticsearch, Kibana (yerelde) | [LAB-11 Rehberi](LAB-11/README.md) |
| **12** | **[LAB-12*](LAB-12/README.md)** | İleri Terraform | Registry modülü, sürüm sabitleme, S3 state kilidi, `import`, drift ve `moved` | [LAB-12 Rehberi](LAB-12/README.md) |
| **13** | [LAB-13](LAB-13/README.md) | Amazon EKS | `eksctl` ile EKS, IRSA, Argo CD ile dağıtım, ADOT ile X-Ray trace | [LAB-13 Rehberi](LAB-13/README.md) |
| **14** | [LAB-14](LAB-14/README.md) | Amazon ECS Fargate | Sunucusuz container: task definition, ECS service, ALB, CloudWatch Container Insights | [LAB-14 Rehberi](LAB-14/README.md) |
| **15** | **[LAB-15*](LAB-15/README.md)** | Terraform, EKS ve GitHub Actions | GitHub Actions içinden Terraform ile EKS ve bütün yığını (uygulama, ALB, izleme, log) kurup silmek | [LAB-15 Rehberi](LAB-15/README.md) |

