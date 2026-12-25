# LAB-07-ENTERPRISE-CICD — Kurumsal CI/CD: GitLab, Jenkins ve Harbor ile Güvenli Dağıtım Hattı

| Seviye | Profil / Araçlar | Açık Portlar |
|---|---|---|
| Orta - İleri | GitLab CE, Jenkins, Harbor OCI Registry, Docker | 8929 (GitLab), 18080 (Jenkins), 18444 / 18082 (Harbor) |

---

### Amaç

Kurumsal DevOps standartlarına uygun olarak; yerel veya bulut ortamında barındırılan GitLab/Jenkins otomasyon sunucusu ve Harbor özel konteyner kayıt defteri (Registry) üzerinde NovaShop mikroservisleri için otomatik derleme, birim test, değiştirilemez (immutable) etiketleme ve zafiyet taramalı uçtan uca güvenli bir CI/CD pipeline'ı kurup işletmek.

---

### Kazanımlar

- Kurumsal CI/CD mimarisinde kod deposu (GitLab), otomasyon motoru (Jenkins/GitLab CI) ve güvenli imaj kayıt defteri (Harbor) entegrasyonunu kurmak.
- Harbor üzerinde en az ayrıcalık (Least Privilege) ilkesiyle çalışan **Robot Hesapları (Robot Accounts)** ve rol tabanlı erişim kontrolü (RBAC) uygulamak.
- İmaj bütünlüğü ve denetlenebilirlik için Harbor üzerinde **Değiştirilemez Etiket (Immutable Tag)** kurallarını yapılandırmak.
- Pipeline aşamasında imajların yerleşik Trivy motoru ile otomatik zafiyet taramasından (CVE scan) geçirilmesini sağlamak.
- `Jenkinsfile` / `.gitlab-ci.yml` bildirimsel (declarative) boru hattı sözdizimi ile çok aşamalı (Multi-stage) derleme ve dağıtım akışını yönetmek.

---

### Ön koşullar ve Hızlı Hazırlık

1. **Sanal Makine Kimliği ve Alan Adı Parametreleri:**
   Çalıştığınız sanal makinenin kimliğini tanımlayın (Varsayılan: `student01`):
   ```bash
   export STUDENT_ID="${STUDENT_ID:-student01}"
   export DOMAIN_NAME="${DOMAIN_NAME:-example.com}"
   ```

2. **Harbor ve Jenkins Servislerinin Başlatılması:**
   Eğer sunucunuzda Harbor veya Jenkins henüz başlatılmadıysa:
   - **Harbor Kurulumu / Başlatma:**
     ```bash
     bash infra/harbor/install_harbor.sh ${STUDENT_ID}
     ```
   - **Jenkins Başlatma:**
     ```bash
     docker compose -f infra/jenkins/docker-compose.yml up -d
     ```
   - **Yerel DNS (/etc/hosts) Otomasyonu (Cloudflare Bağımsız Çalışma):**
     Cloudflare proxy gecikmelerini ve Docker login timeout hatalarını tamamen aşmak için yerel çözümlemeyi uygulayın:
     ```bash
     sudo bash scripts/setup-local-dns.sh 127.0.0.1 ${STUDENT_ID}
     ```

3. **Gerekli Araçlar:** Docker Engine, Docker Compose v2, `curl`, Git.

4. **Boş Disk Alanı:** Image derlemeleri ve kind kümesi aynı diske yazar. Disk dolarsa Pod'lar `ErrImagePull` durumunda kalır, Jenkins `no space left on device` hatasıyla durur. Başlamadan önce ve hata aldığınızda `Avail` ve `Use%` sütunlarını kontrol edin.
   ```bash
   df -h /
   ```

---

### Mimari

```mermaid
graph TD
    Developer([Geliştirici / CI Operatörü]) -->|Git Push| Repo[GitLab / Git Deposu]
    
    subgraph Enterprise_CI_CD_Katmani ["Kurumsal CI/CD Katmanı (Cockpit / Sanal Makine)"]
        Repo -->|Webhook Tetikleme| CI[Jenkins / GitLab CI Runner]
        
        subgraph Pipeline_Asamalari ["Pipeline Aşamaları"]
            CI --> Step1[1. Checkout & Java 25 Test]
            Step1 --> Step2[2. Multi-stage Docker Build]
            Step2 --> Step3[3. Harbor Login Robot Account]
            Step3 --> Step4[4. Docker Push Immutable Tag]
        end

        subgraph Harbor_Registry ["Harbor OCI Registry (:18082 / :18444)"]
            Step4 --> HarborRepo[(Harbor Project: novashop)]
            HarborRepo --> Trivy[Yerleşik Trivy Zafiyet Taraması]
            HarborRepo --> Policy[Immutable Tag Kuralı: v* ve SHA-*]
        end
    end

    HarborRepo -.->|Güvenli İmaj Çekme| TargetEnv([Kubernetes Kind :30080 / Hedef Ortam])
```

---

### Erişim Modelleri ve Kimlik Bilgileri (Credentials)

| Servis | Model B: Kurumsal DNS (Cockpit / SSL) | Model A: Doğrudan IP:Port | Kullanıcı Adı | Varsayılan Parola |
| :--- | :--- | :--- | :---: | :---: |
| **Harbor Registry** | `https://${STUDENT_ID}-harbor.${DOMAIN_NAME}` | `http://<SUNUCU_IP>:18444` veya `:18082` | `admin` | `Harbor12345` |
| **Jenkins CI** | `https://${STUDENT_ID}-jenkins.${DOMAIN_NAME}` | `http://<SUNUCU_IP>:18080` veya `:8081` | `admin` | İlk kurulum parolası (`initialAdminPassword`) |
| **GitLab CE** | `https://${STUDENT_ID}-gitlab.${DOMAIN_NAME}` | `http://<SUNUCU_IP>:8929` veya `:18929` | `root` | `.env` içindeki parola |

---

### Adımlar

#### 1. Harbor Konteyner Kayıt Defterinde Proje Yapılandırması

Harbor web arayüzünü açın, kullanıcı adını (1) ve parolayı (2) yazıp **Log In** düğmesine (3) basın.

![Harbor giriş ekranı](images/01-harbor-giris.png)

**Projects > New Project** ile proje adına `novashop` yazın (1), **Public** kutusunu boş bırakın (2, proje Private olur) ve **OK** düğmesine (3) basın.

![Yeni proje](images/02-yeni-proje.png)

Proje listesinden `novashop` projesine girin. **Policy** sekmesinde (1) **Tag Immutability** bölümünü (2) açıp **Add Rule** düğmesine (3) basın.

![Tag Immutability sekmesi](images/03-immutability-sekmesi.png)

**Tags** satırındaki `**` yerine `v*,sha-*` yazın (1) ve **Add** düğmesine (2) basın. Bu kural aynı sürüm etiketiyle farklı bir image yüklenmesini engeller.

![Immutability kuralı](images/04-immutability-kurali.png)

Projenin **Configuration** sekmesinde (1) **Automatically scan images on push** kutusunu işaretleyin (2) ve sayfanın altındaki **Save** düğmesine basın.

![Otomatik zafiyet taraması](images/05-otomatik-tarama.png)

---

#### 2. En Az Ayrıcalıklı Robot Hesabı (Robot Account) Tanımlama

Pipeline için insan kullanıcı yerine yalnız bu projeye yetkili bir robot hesabı üretin. `novashop` projesinde **Robot Accounts > New Robot Account** yolunu izleyin. **Name** alanına `novashop-cicd` (1), **Expiration time** alanına `30` yazın (2) ve **Next** düğmesine (3) basın.

![Robot hesabı bilgileri](images/06-robot-bilgi.png)

**Repository** satırında **Pull**, **Push** ve **Read** kutularını işaretleyin (1), **Finish** düğmesine (2) basın.

![Robot hesabı izinleri](images/07-robot-izinleri.png)

Hesabın adı `robot$novashop+novashop-cicd` olur. **Secret** değerini (1) sağındaki kopyalama simgesiyle alıp güvenli bir yere kaydedin; bu ekran bir daha açılmaz.

![Robot hesabı secret](images/08-robot-secret.png)

---

#### 3. Bildirimsel Pipeline Tanımı (`Jenkinsfile` / `.gitlab-ci.yml`)

Reponun kök dizininde kurumsal dağıtım hattını tanımlayan `Jenkinsfile` dosyasını inceleyin:

```bash
cat ~/novashop/Jenkinsfile
```
Aşamalar sırayla kaynak kontrolü, JDK 25 container'ında birim testler, güvenlik denetimi, image derleme ve robot hesabıyla Harbor'a push işlemidir.

##### Pipeline'ı Jenkins'te çalıştırma

Jenkins'te Docker CLI ve **Pipeline**, **Git**, **Credentials Binding**, **Workspace Cleanup** eklentileri bulunmalıdır. Jenkins'i açıp giriş yapın.

**Manage Jenkins > Credentials > System > Global credentials > Add Credentials** yolunda **Username with password** seçin. **Username** alanına `robot$novashop+novashop-cicd` (1), **Password** alanına robot Secret değerini (2), **ID** alanına `harbor-robot-credentials` (3) yazıp **Create** düğmesine (4) basın.

![Jenkins kimlik bilgisi](images/17-jenkins-kimlik.png)

**New Item** ile ad olarak `novashop-cicd` yazın (1), **Pipeline** seçin (2) ve **OK** düğmesine (3) basın.

![Yeni Pipeline job](images/18-jenkins-yeni-job.png)

**This project is parameterized** kutusunu işaretleyip (1) **Add Parameter > String Parameter** seçin. **Name** alanına `HARBOR_HOST` (2), **Default Value** alanına Harbor adresinizi, örneğin `127.0.0.1:18444` (3) yazın.

![HARBOR_HOST parametresi](images/19-jenkins-parametre.png)

**Pipeline** bölümünde **Definition** olarak **Pipeline script from SCM**, **SCM** olarak **Git** seçin. **Repository URL** alanına `https://github.com/hakanbayraktar/novashop.git` (1), **Branch Specifier** alanına `*/main` (2) yazın, **Script Path** `Jenkinsfile` (3) kalsın ve **Save** düğmesine (4) basın.

![Pipeline SCM ayarı](images/20-jenkins-scm.png)

**Build with Parameters** ekranında adresi kontrol edip (1) **Build** düğmesine (2) basın.

![Build başlatma](images/21-jenkins-build.png)

Bütün aşamalar yeşil olmalıdır. İlk çalıştırma, image'lar ve Maven bağımlılıkları indiği için 15 dakika kadar sürebilir. Harbor'da `novashop/novashop-ui` repository'sinde `sha-...` etiketli image görünür.

![Pipeline sonucu](images/24-jenkins-sonuc.png)

---

#### 4. Kurumsal GitLab CI Boru Hattı (`.gitlab-ci.yml`) ve Kind K8s Dağıtımı

Self-Hosted GitLab ortamında (`https://${STUDENT_ID}-gitlab.${DOMAIN_NAME}/root/novashop` veya `http://<SUNUCU_IP>:8929/root/novashop`) kod doğrulamadan Harbor Registry push ve Kind Kubernetes kümesine dağıtıma kadar tüm yaşam döngüsü tek bir bildirimsel pipeline ile otomatikleştirilmiştir:

```bash
cat ~/novashop/.gitlab-ci.yml
```
`unit-tests` testleri JDK 25 image'ında çalıştırır, `build-and-push-harbor` image'ı Harbor'a gönderir, `deploy-to-kind` image'ı kind kümesine aktarıp Helm ile dağıtır.

##### Pipeline Çalıştırma ve Takip Adımları:

GitLab'da Docker soketini (`/var/run/docker.sock`) kullanabilen bir Docker executor runner kayıtlı olmalıdır.

GitLab'da **New project > Create blank project** ile proje adına `novashop` yazın (1), **Initialize repository with a README** işaretini kaldırın (2) ve **Create project** düğmesine (3) basın.

![GitLab projesi](images/22-gitlab-proje.png)

Projede **Settings > CI/CD > Variables > Add variable** ile **Visibility** olarak **Masked** seçin, **Key** alanına `HARBOR_ROBOT_SECRET` (1), **Value** alanına robot Secret değerini (2) yazıp **Add variable** düğmesine (3) basın. Harbor'ınız 18082 dışında bir adresteyse aynı yolla `HARBOR_HOST` değişkenini de ekleyin, örneğin `127.0.0.1:18444`.

![CI/CD değişkeni](images/23-gitlab-degisken.png)

Repo klasörüne geçin.

```bash
cd ~/novashop
```

GitLab adresini `selfhosted` adıyla ekleyin; portu kendi kurulumunuza göre yazın.

```bash
git remote add selfhosted http://localhost:8929/root/novashop.git
```

Kodu push edin; kullanıcı adı olarak `root` ve GitLab parolanız sorulur.

```bash
git push selfhosted main
```

**Build > Pipelines** sayfasında pipeline numarasına tıklayın. Job'lar elle başlatılır: önce `unit-tests` job'ının oynat düğmesine (1) basın, yeşil olunca `build-and-push-harbor` job'ını aynı şekilde başlatın. `cloudflare_dns_sync` job'ını başlatmayın; DNS kaydı değiştirir.

![Pipeline](images/25-gitlab-pipeline.png)

`build-and-push-harbor` bitince Harbor'da `novashop/ui` repository'si görünür; ilk derleme 10 dakikayı geçebilir.

`deploy-to-kind` job'ı `novashop-cluster` adlı kind kümesine dağıtır. Job; `kubectl`, `helm` ve `kind` araçlarını kendi kurar, `kind` ağına bağlanır ve kümenin kubeconfig'ini alır. Job'ı başlatmadan önce kümeyi sunucuda oluşturun.

```bash
kind create cluster --config ~/novashop/deploy/k8s/kind-cluster-config.yaml
```

`deploy-to-kind` job'ının oynat düğmesine basın. Üç job da yeşil olmalıdır.

![Pipeline sonucu](images/26-gitlab-sonuc.png)

Pod'ları kontrol edin; image'lar indikten sonra birkaç dakika içinde hepsi `1/1 Running` olur.

```bash
kubectl --context kind-novashop-cluster get pods -n novashop
```
Servisi şu adreslerden açın:

- **Model A (Doğrudan IP:Port):** `http://<SUNUCU_IP>:30080`
- **Model B (Kurumsal HTTPS):** `https://${STUDENT_ID}-kind.${DOMAIN_NAME}`

---

#### 5. Değiştirilemez Etiket (Immutable Tag) Korumasını Test Etme

Harbor üzerinde aynı etiketle ikinci kez farklı bir image yüklenemediğini doğrulayın. Komutlardaki `127.0.0.1:18444` adresi, Harbor'ın aynı sunucuda çalıştığı kuruluma göredir; Harbor'ınız 18082 portundaysa onu yazın.

Repo klasörüne geçin.

```bash
cd ~/novashop
```

UI image'ını derleyin (LAB-03 veya LAB-06'dan duruyorsa kısa sürer).

```bash
docker build -t novashop-ui:v0.1.0 src/ui
```

Robot hesabıyla giriş yapın; parola sorulduğunda Secret değerini yapıştırın. `Login Succeeded` görülür.

```bash
docker login 127.0.0.1:18444 -u 'robot$novashop+novashop-cicd'
```

Image'ı Harbor adresiyle etiketleyin.

```bash
docker tag novashop-ui:v0.1.0 127.0.0.1:18444/novashop/novashop-ui:v0.1.0
```

İlk push başarılı olur.

```bash
docker push 127.0.0.1:18444/novashop/novashop-ui:v0.1.0
```

Farklı bir image indirin.

```bash
docker pull alpine:3.22
```

Onu aynı etiketle etiketleyin.

```bash
docker tag alpine:3.22 127.0.0.1:18444/novashop/novashop-ui:v0.1.0
```

Tekrar push edin.

```bash
docker push 127.0.0.1:18444/novashop/novashop-ui:v0.1.0
```
*Beklenen çıktının son satırı:*
```text
error from registry: Failed to process request due to 'novashop-ui:v0.1.0' configured as immutable.
```
Bu hata, üretim ortamlarında sürüm karmaşasını ve etiketin sonradan değiştirilmesini önler.

---

#### 6. Harbor Zafiyet Raporunu İnceleme

`novashop` projesinin **Repositories** sekmesinde (1) `novashop/novashop-ui` satırına (2) tıklayın.

![Repositories sekmesi](images/09-repositories.png)

**Vulnerabilities** sütunu (1) toplam ve düzeltilebilir CVE sayısını gösterir; tarama sürerken birkaç dakika bekleyin. CVE listesi için image digest'ine (2) tıklayın. `Critical`, `High`, `Medium` ve `Low` seviyeli bulgular listelenir.

![Zafiyet sütunu](images/10-zafiyet-sutunu.png)

---

#### 7. Otomatik Laboratuvar Doğrulama Betiğini Çalıştırma

CI/CD pipeline dosyalarını ve Harbor Registry erişilebilirliğini otomatik test betiği ile doğrulayın:

```bash
# Harbor'ınız 18082 portundaysa adres vermeyin; 18444 ise adresi yazın
bash scripts/verify/verify-lab-07.sh 127.0.0.1:18444
```
Kurumsal alan adıyla kontrol için betiğe `<SUBDOMAIN>-harbor.<DOMAIN_NAME>` verin.

*Beklenen çıktı:*
```text
=== [LAB-07] Kurumsal CI/CD ve Harbor Doğrulama Başlatılıyor ===
✅ Jenkinsfile bildirimsel pipeline tanımı mevcut.
✅ .gitlab-ci.yml GitLab CI pipeline tanımı mevcut.
✅ GitHub Actions iş akışları mevcut.
2. Harbor canlı servis kontrolü yapılıyor: http://127.0.0.1:18444
✅ Harbor API ping başarılı (pong).
✅ Harbor genel sağlık durumu: healthy.
=== [LAB-07] Kurumsal CI/CD Doğrulama Tamamlandı ===
```

---

### Troubleshooting

#### Senaryo 1: Docker Push Sırasında `x509: certificate signed by unknown authority`
- **Belirti:** Pipeline veya terminalde `docker push` komutunun SSL sertifika hatası vermesi.
- **Muhtemel Neden:** Harbor için üretilen kendinden imzalı sertifikanın veya CA'in Docker daemon güvenilir sertifika dizinine eklenmemiş olması.
- **Teşhis Komutu:**
  ```bash
  ls /etc/docker/certs.d/harbor.novashop.local:8443/ca.crt
  ```
- **Güvenli Çözüm:** Harbor CA sertifikasını `/etc/docker/certs.d/<HARBOR_URL>/ca.crt` yoluna kopyalayın ve Docker servisini yeniden başlatın: `sudo systemctl restart docker`.

#### Senaryo 2: Pipeline Bellek Yetersizliği Nedeniyle Çöküyor (OOMKilled)
- **Belirti:** GitLab Runner veya Jenkins Agent Java derleme sırasında aniden duruyor.
- **Muhtemel Neden:** Sanal makinede GitLab CE ve Jenkins'in aynı anda çalıştırılması (sistem bellek sınırı ihlali).
- **Güvenli Çözüm:** Yalnızca bir otomasyon motorunu (tercihen hafif Jenkins veya GitLab Runner) aktif tutun; diğer konteynerleri durdurun: `docker compose down`.

---

### Güvenlik Notu

1. **İnsan Parolası Kullanmama Kuralı:**
   - Pipeline'lar asla geliştirici kullanıcı adı/şifresiyle çalıştırılmaz. Süresi sınırlandırılmış ve yalnızca ilgili projeye yetkili Robot Hesapları kullanılır.
2. **Değiştirilemezlik (Immutability):**
   - Tüm yayın sürümleri (`v*`) değiştirilemez olarak kilitlenir.
3. **Zafiyet Eşiği (Quality Gate):**
   - Kritik (Critical) seviyeli zafiyet içeren imajların dağıtım aşamasına geçmesi Harbor dağıtım engelleme kuralları ile durdurulur.

---

### Cleanup / Rollback

Harbor'da immutable etiket bulunan repository silinemez, önce kuralı silin. `novashop` projesinde **Policy > Tag Immutability** bölümünde **Action** (1) > **Delete** (2) seçin.

![Immutability kuralını silme](images/14-kural-silme.png)

**Repositories** sekmesinde `novashop/novashop-ui` kutusunu, GitLab bölümünü yaptıysanız `novashop/ui` kutusunu da işaretleyin (1), **Delete** düğmesine (2) basın ve onaylayın.

![Repository silme](images/15-repository-silme.png)

**Projects** listesinde `novashop` kutusunu işaretleyin (1), **Action** (2) > **Delete** (3) seçin ve onaylayın. Robot hesabı da projeyle birlikte silinir.

![Proje silme](images/16-proje-silme.png)

Robot oturumunu kapatın.

```bash
docker logout 127.0.0.1:18444
```

Bu labda kullanılan yerel image etiketini silin.

```bash
docker rmi 127.0.0.1:18444/novashop/novashop-ui:v0.1.0
```

Derlediğiniz image'ı silin.

```bash
docker rmi novashop-ui:v0.1.0
```

Değiştirilemez etiket denemesinde indirdiğiniz image'ı silin.

```bash
docker rmi alpine:3.22
```

Jenkins pipeline'ının test için indirdiği JDK image'ını silin (Jenkins bölümünü yapmadıysanız bu adımı atlayın).

```bash
docker rmi public.ecr.aws/docker/library/eclipse-temurin:25-jdk
```

Jenkins'te `novashop-cicd` job'ını **Delete Pipeline** ile, `harbor-robot-credentials` kimlik bilgisini **Manage Jenkins > Credentials** sayfasından açıp sağ üstteki üç nokta menüsünden silin. GitLab'da `novashop` projesini **Settings > General > Advanced > Delete project** ile silin. GitLab projeyi hemen silmez, ileri bir tarihe planlar; hemen silmek için projeyi **Inactive** sekmesinden açıp aynı yerde **Delete permanently** seçin.

Pipeline'ların derlediği image'lar Docker'da kalır; adlarını listeleyip `docker rmi` ile silin. Harbor'ınız başka bir adresteyse (örneğin 18082 portu) komutlardaki `127.0.0.1:18444` yerine kendi adresinizi yazın.

```bash
docker images "127.0.0.1:18444/novashop/*"
```

kind kümesini silin.

```bash
kind delete cluster --name novashop-cluster
```

Eklediğiniz git adresini kaldırın.

```bash
git -C ~/novashop remote remove selfhosted
```

Harbor veya Jenkins'i yalnız bu lab için başlattıysanız, başlattığınız compose dosyasıyla durdurun (Jenkins için `docker compose -f infra/jenkins/docker-compose.yml down`).

---

### Pratik Uygulama Görevi

1. `novashop` projesinde **Policy > Tag Retention > Add Rule** ile bir saklama kuralı tanımlayın: **retain the most recently pushed # artifacts** (1), sayı `5` (2), **Add** (3).

![Saklama kuralı](images/11-retention-kurali.png)

2. **Schedule > Edit** ile **Weekly** seçin (1) ve **Save** düğmesine (2) basıp çıkan uyarıda **OK** deyin. Sonra **Dry Run** düğmesine (3) basın.

![Zamanlama](images/12-retention-zamanlama.png)

3. **Dry Run** (1) hiçbir şeyi silmez. Listedeki çalışmayı açıp **Retained/Total** sütununda (2) kaç artifact'in saklanacağını kontrol edin.

![Dry Run sonucu](images/13-retention-dry-run.png)

Temizlik adımlarını görevden sonra yapın.
