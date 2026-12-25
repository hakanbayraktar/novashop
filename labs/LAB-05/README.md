# LAB-05-GITHUB-ACTIONS — GitHub Actions, Docker Hub ve Otomatik EC2 Dağıtımı

| Profil / Araçlar | Açık Portlar |
|---|---|
| GitHub Actions, Docker Hub, AWS EC2 (Ubuntu 26.04), Docker Compose, Java 25 | EC2 üzerinde 22 (SSH), 80 (HTTP), 443 (HTTPS), 8888 (mağaza) |

---

## Amaç

- AWS konsoluna girmeden, GitHub Actions ile Docker kurulu bir EC2 sunucusu açmak.
- `src/ui` servisini test edip image olarak Docker Hub'a göndermek.
- Aynı image'ı SSH ile sunucuya dağıtmak ve sağlık kontrolüyle doğrulamak.
- Yeni sürüm çıkarmak ve hatalı bir sürümden geri dönmek (rollback).

---

## Ön Koşullar

- [LAB-01](../LAB-01/README.md) tamamlanmış olmalı: GitHub hesabınız, `~/novashop` klasörünüz ve push yapabildiğiniz bir Personal Access Token (classic token'da `repo` ve `workflow` yetkisi).
- [hub.docker.com](https://hub.docker.com/) üzerinde ücretsiz bir Docker Hub hesabı.
- EC2 instance, security group ve key pair oluşturabilen bir IAM kullanıcısının **uzun süreli** access key'i (`AKIA` ile başlar) ve secret access key'i. Workflow session token kullanmaz; geçici anahtarlar çalışmaz.
- AWS hesabının `us-east-1` bölgesinde default VPC.
- Terminalde `git`, `curl`, `ssh`, `scp` ve ayarlanmış (`aws configure`) AWS CLI.

Bu lab AWS'de ücretli kaynak açar. EC2 sunucusu, diski ve public IP adresi siz silene kadar saatlik ücret yazar. Lab bitince [Temizlik](#temizlik) bölümünü mutlaka uygulayın.

---

## Mimari ve Çalışma Modeli

İki workflow (GitHub Actions'ın çalıştırdığı iş akışı dosyası) vardır. Birincisi sunucuyu bir kez kurar; ikincisi her yeni sürümü dağıtır.

```mermaid
flowchart TD
    You([Siz]) -->|Run workflow| W1[01 - Altyapı workflow'u]
    W1 -->|AWS CLI + user data| EC2[(EC2 sunucusu<br/>Docker ve Compose)]
    You -->|git push veya Run workflow| W2[02 - Dağıtım workflow'u]
    W2 -->|1. mvnw test, image build| DH[(Docker Hub<br/>kullanici/novashop-ui:SHA)]
    W2 -->|2. SSH| EC2
    EC2 -->|docker pull| DH
    EC2 -->|docker compose up -d| APP[ui :8888 ve catalog]
```

GitHub'a gireceğiniz değerler iki türdür:

| Tür | Özelliği | Bu labda |
|---|---|---|
| Secret | Şifreli saklanır, kaydedildikten sonra değeri görünmez | Parola, token, anahtar |
| Variable | Düz metin görünür | Bölge, kullanıcı adı, sunucu IP'si |

---

## Adım Adım Uygulama Rehberi

### 1. Reponuzun kendi GitHub hesabınızda olduğunu kontrol edin

Proje klasörüne geçin:

```bash
cd ~/novashop
```

Uzak repo adresine bakın:

```bash
git remote -v
```

Adreste kendi kullanıcı adınızı görmelisiniz: `https://github.com/<GITHUB_USERNAME>/novashop.git`. Secret'lar ve workflow'lar bu repoda çalışacak.

<details><summary><strong>İsteğe bağlı: Adreste hâlâ hakanbayraktar yazıyorsa (fork açın)</strong></summary>

`https://github.com/hakanbayraktar/novashop` sayfasında sağ üstteki **Fork** düğmesine, ardından **Create fork** düğmesine basın. Sonra yerel klasörü kendi fork'unuza bağlayın; `<GITHUB_USERNAME>` yerine kendi kullanıcı adınızı yazın:

```bash
git remote set-url origin https://github.com/<GITHUB_USERNAME>/novashop.git
```

</details>

Tarayıcıda kendi reponuzu açıp **Actions** sekmesine tıklayın. Fork kullanıyorsanız GitHub workflow'ları kapalı tutar; **I understand my workflows, go ahead and enable them** düğmesine basın. Bu düğme görünmüyorsa Actions zaten açıktır.

### 2. Docker Hub token'ı oluşturun

Token, GitHub Actions'ın parolanız yerine kullanacağı anahtardır.

1. [app.docker.com](https://app.docker.com/) adresinde oturum açın.
2. Sağ üstteki profil simgesinden **Account settings** sayfasını açın.
3. **Personal access tokens** bölümünde **Generate new token** düğmesine basın.
4. **Access token description** alanına `novashop-lab05` yazın.
5. **Expiration date** için labı bitireceğiniz günü kapsayan bir süre seçin. Süresi dolan token ile dağıtım hata verir.
6. **Access permissions** alanında **Read & Write** seçin.
7. **Generate** düğmesine basın ve `dckr_pat_` ile başlayan token'ı kopyalayın.

Token yalnız bu ekranda, bir kez gösterilir. 4. adımda `DOCKERHUB_TOKEN` secret'ına yapıştırana kadar pencereyi kapatmayın; kaybederseniz yenisini oluşturun.

Docker Hub kullanıcı adınızı (e-posta adresi değil) da not edin; aynı sayfada görünür.

### 3. SSH anahtarını hazırlayın

GitHub Actions sunucuya bu anahtarla bağlanacak. Komutları `novashop` klasörünün bulunduğu makinede çalıştırın.

Anahtar klasörünü oluşturun:

```bash
mkdir -p ~/.ssh
```

Daha önce (LAB-02'de) oluşturulmuş bir anahtar var mı bakın:

```bash
ls ~/.ssh/novashop-key.pem
```

Dosya adı yazıyorsa anahtarınız var: **üzerine yazmayın**, sonraki komutu atlayın. `No such file or directory` yazıyorsa oluşturun:

```bash
ssh-keygen -t ed25519 -f ~/.ssh/novashop-key.pem -N ""
```

`Overwrite (y/n)?` sorusu gelirse `n` yazın.

<details><summary><strong>İsteğe bağlı: Windows PowerShell'de anahtar oluşturma</strong></summary>

Komut parola sorduğunda iki kez Enter'a basın:

```powershell
ssh-keygen -t ed25519 -f "$HOME\.ssh\novashop-key.pem"
```

</details>

Anahtarın AWS'de de kayıtlı olup olmadığına bakın:

```bash
aws ec2 describe-key-pairs --key-names novashop-key --region us-east-1 --query "KeyPairs[].KeyName" --output text
```

`InvalidKeyPair.NotFound` hatası beklenen durumdur; workflow anahtarı kendisi kaydeder. `novashop-key` yazıyorsa AWS'deki kayıt, elinizdeki `.pem` dosyasının eşi olmalıdır. Eşi olan dosya sizde yoksa kaydı silin:

```bash
aws ec2 delete-key-pair --key-name novashop-key --region us-east-1
```

Şimdi private key'i panoya kopyalayın. Kopyaladığınız metin `-----BEGIN` satırıyla başlamalı, `-----END` satırıyla bitmeli ve ikisi de dahil olmalıdır. Bulunduğunuz sisteme ait tek komutu çalıştırın.

Linux (SSH ile bağlandığınız sunucu dahil): dosyayı ekrana yazdırın, tamamını seçip kopyalayın (çoğu terminalde `Ctrl+Shift+C`):

```bash
cat ~/.ssh/novashop-key.pem
```

macOS:

```bash
pbcopy < ~/.ssh/novashop-key.pem
```

Windows PowerShell:

```powershell
Get-Content -Raw "$HOME\.ssh\novashop-key.pem" | Set-Clipboard
```

Private key'i repoya eklemeyin, sohbet ya da e-postayla göndermeyin ve workflow artifact'i olarak yüklemeyin.

### 4. Beş secret'ı ekleyin

Reponuzda sırayla **Settings** > sol menüde **Secrets and variables** > **Actions** sayfasını açın. **Secrets** `(1)` sekmesindeyken **New repository secret** `(2)` düğmesine basın.

![Secrets sekmesi ve New repository secret düğmesi](images/01-secrets-sayfasi.png)

Açılan formda **Name** `(1)` alanına secret'ın adını, **Secret** `(2)` alanına değerini yazın ve **Add secret** `(3)` düğmesine basın.

![Yeni secret formu](images/02-secret-formu.png)

Aşağıdaki beş secret'ı bu formla tek tek ekleyin. Adları aynen kopyalayın; değerin başında ya da sonunda boşluk kalmasın.

| Sıra | Name | Secret alanına yapıştıracağınız değer |
|---|---|---|
| 1 | `DOCKERHUB_USERNAME` | Docker Hub kullanıcı adınız |
| 2 | `DOCKERHUB_TOKEN` | 2. adımdaki `dckr_pat_` ile başlayan token |
| 3 | `AWS_ACCESS_KEY_ID` | IAM access key (`AKIA...`) |
| 4 | `AWS_SECRET_ACCESS_KEY` | Aynı anahtarın secret access key'i |
| 5 | `EC2_SSH_KEY` | 3. adımda kopyaladığınız private key'in tamamı |

Secret'ın değeri sonradan görülemez, bu yüzden her değeri kopyalar kopyalamaz yapıştırın. Her **Add secret** sonrasında listede doğru adın belirdiğini kontrol edin; yanlış değer yapıştırdığınızı düşünüyorsanız satırdaki kalem simgesiyle yeniden girin.

AWS değerleri, IAM konsolunda access key oluştururken indirdiğiniz CSV dosyasındadır. `aws configure` ile kaydettiyseniz `~/.aws/credentials` dosyasında da bulunur.

Sonunda listede beş ad görünmelidir:

![Beş secret eklenmiş liste](images/03-secret-listesi.png)

### 5. İki variable ekleyin

Aynı sayfada **Variables** `(1)` sekmesine geçin ve **New repository variable** `(2)` düğmesine basın.

![Variables sekmesi ve New repository variable düğmesi](images/04-variables-sayfasi.png)

Formda **Name** ve **Value** alanlarını doldurup **Add variable** düğmesine basın. İki variable ekleyin:

| Name | Value |
|---|---|
| `AWS_REGION` | `us-east-1` |
| `EC2_USER` | `ubuntu` |

Üçüncü variable olan `EC2_HOST`'u sunucu kurulduktan sonra, 8. adımda ekleyeceksiniz.

### 6. Altyapı workflow'unu reponuza ekleyin

GitHub yalnız `.github/workflows/` klasöründeki workflow'ları çalıştırır. Proje klasörüne dönün:

```bash
cd ~/novashop
```

Klasörü oluşturun:

```bash
mkdir -p .github/workflows
```

Altyapı workflow'unu kopyalayın:

```bash
cp labs/LAB-05/infra-workflow.yml .github/workflows/infra-ec2.yml
```

Dosyayı ekleyin:

```bash
git add .github/workflows/infra-ec2.yml
```

```bash
git commit -m "ci: EC2 altyapı workflow'unu etkinleştir"
```

```bash
git push origin main
```

`nothing to commit` ve `Everything up-to-date` yazıyorsa dosya reponuzda zaten vardır; devam edin.

`deploy.yml` dosyasını henüz kopyalamayın. `EC2_HOST` tanımlanmadan çalışırsa boşuna hata verir.

### 7. Sunucuyu kurun

Bu workflow'u **bir kez** çalıştırın. Her çalıştırma yeni ve ücretli bir sunucu açar.

1. Reponuzda **Actions** `(1)` sekmesini açın.
2. Sol listeden **01 - AWS EC2 Altyapı Kurulumu (Infra Provisioning)** `(2)` workflow'unu seçin.
3. Sağdaki **Run workflow** `(3)` düğmesine basın.
4. **EC2 Instance Tipi** `t3.small`, **AWS Bölgesi** `us-east-1` kalsın; yeşil **Run workflow** `(4)` düğmesine basın.

![Altyapı workflow'unu başlatma](images/05-run-workflow.png)

Workflow şunları yapar: `novashop-web-sg` security group'unu (22, 80, 443, 8888 portları açık) ve `novashop-key` key pair'ini hazırlar, Ubuntu 26.04 sunucusunu `novashop-docker-host` adıyla başlatır ve Docker ile Compose'u kurar. AWS'ye yalnız public key gönderilir. GitHub runner'larının IP adresi sabit olmadığı için SSH portu herkese açıktır.

Sayfayı yenileyin, listede çıkan çalışmaya tıklayın ve yeşil tik çıkana kadar bekleyin. **Status** `(1)` alanında `Success` yazınca sayfanın altındaki özetten **Public IP** `(2)` değerini kopyalayın.

![Başarılı altyapı çalışması ve Public IP](images/06-infra-ozet.png)

Özetteki IP sizde farklı olacaktır. Kırmızı çarpı görürseniz [Sorun Giderme](#sorun-giderme) bölümüne bakın.

### 8. EC2_HOST variable'ını ekleyin ve sunucuyu bekleyin

**Settings > Secrets and variables > Actions > Variables** sayfasında **New repository variable** düğmesine basın. **Name** `(1)` alanına `EC2_HOST`, **Value** `(2)` alanına Public IP'yi yazıp **Add variable** `(3)` düğmesine basın. Değere `http://` ya da port eklemeyin.

![EC2_HOST variable formu](images/07-variable-formu.png)

Listede üç variable görünmelidir:

![Üç variable eklenmiş liste](images/08-variable-listesi.png)

Aynı IP'yi terminalde de tanımlayın; `<EC2_HOST>` yerine kendi Public IP'nizi yazın. Yeni bir terminal açarsanız bu komutu yeniden çalıştırın:

```bash
EC2_HOST=<EC2_HOST>
```

Sunucu açıldıktan sonra Docker kurulumu bir süre daha devam eder. Bitmesini bekleyin:

```bash
ssh -i ~/.ssh/novashop-key.pem -o StrictHostKeyChecking=accept-new ubuntu@$EC2_HOST cloud-init status --wait
```

`status: done` yazmalıdır. `Connection refused` alırsanız sunucu henüz açılıyordur; komutu yeniden çalıştırın.

Docker'ın `sudo` olmadan çalıştığını kontrol edin:

```bash
ssh -i ~/.ssh/novashop-key.pem ubuntu@$EC2_HOST docker compose version
```

`Docker Compose version` ile başlayan bir satır görmelisiniz.

### 9. Dağıtım workflow'unu ekleyip çalıştırın

```bash
cp labs/LAB-05/deploy-workflow.yml .github/workflows/deploy.yml
```

```bash
git add .github/workflows/deploy.yml
```

```bash
git commit -m "ci: dağıtım workflow'unu etkinleştir"
```

```bash
git push origin main
```

Bu push **02 - NovaShop CI/CD Pipeline (Docker Hub & EC2 Deploy)** workflow'unu kendiliğinden başlatır. Workflow, `main` branch'ine `src/ui/` altında ya da `deploy.yml` dosyasında bir değişiklik push edildiğinde çalışır.

`nothing to commit` yazdıysa dosya reponuzda zaten vardır ve push bir şey başlatmaz. Elle başlatın: **Actions** sekmesi > **02 - NovaShop CI/CD Pipeline (Docker Hub & EC2 Deploy)** > **Run workflow** > **Run workflow**. Aynı yolu bir çalışmayı yeniden başlatmak istediğinizde de kullanabilirsiniz.

![Dağıtım workflow'unu elle başlatma](images/10-dagitim-baslatma.png)

### 10. Dağıtımı izleyin ve mağazayı açın

**Actions** sekmesinde en üstteki çalışmaya tıklayın. İki job sırayla yeşil olmalıdır:

| Job | Ne yapar | Log'da aranacak satır |
|---|---|---|
| **Build, Test & Push to Docker Hub** | Java 25 ile `./mvnw test`, image build, `kullanici/novashop-ui:<commit SHA>` olarak push | Adımların hepsinde yeşil tik |
| **Deploy to EC2 with Docker Compose** | SSH ile `docker-compose.prod.yml` yazar, image'ı çeker, `ui` ve `catalog` container'larını başlatır | `Dağıtım Başarıyla Tamamlandı!` ve `Canlı sistem başarıyla doğrulandı!` |

Bir job'a tıklayınca adımları, bir adıma tıklayınca log'unu görürsünüz. Workflow'un sağlık kontrolü `/actuator/health` adresine 15 kez bakar.

![Yeşil iki job ve Success durumu](images/11-dagitim-sonuc.png)

Sağlık adresini kendiniz de sorgulayın:

```bash
curl -s http://$EC2_HOST:8888/actuator/health
```

Yanıtta `"status":"UP"` yazmalıdır.

```bash
curl -s http://$EC2_HOST:8888/home | grep -o "<title>[^<]*</title>"
```

`<title>NovaShop DevOps Store</title>` yazmalıdır. Tarayıcıda `http://<EC2_HOST>:8888/` adresini açın (`<EC2_HOST>` yerine Public IP); mağazanın ana sayfası gelmelidir. Adres `http` ile başlar, `https` ile değil.

![Yayındaki mağaza; çerçevedeki başlığı 11. adımda değiştireceksiniz](images/12-magaza.png)

Docker Hub'da **Repositories** sayfasında `novashop-ui` repository'sini ve commit SHA ile aynı tag'i göreceksiniz.

### 11. Yeni bir sürüm yayınlayın

Ana sayfadaki "Featured DevOps Gear" başlığını değiştirin:

```bash
sed -i.bak 's/^home.popularitems=.*/home.popularitems=Featured DevOps Gear v2/' src/ui/src/main/resources/lang/messages.properties
```

`sed` komutunun bıraktığı yedek dosyayı silin:

```bash
rm src/ui/src/main/resources/lang/messages.properties.bak
```

Değişikliği kontrol edin:

```bash
git diff src/ui/src/main/resources/lang/messages.properties
```

```bash
git add src/ui/src/main/resources/lang/messages.properties
```

```bash
git commit -m "feat: ana sayfa başlığını güncelle"
```

```bash
git push origin main
```

Dosya `src/ui/` altında olduğu için dağıtım workflow'u kendiliğinden başlar. Çalışma yeşil olunca yeni başlığı sorgulayın:

```bash
curl -s http://$EC2_HOST:8888/home | grep -o "Featured DevOps Gear v2"
```

`Featured DevOps Gear v2` yazmalıdır.

### 12. Hatalı bir sürümden geri dönün (rollback)

GitHub workflow'u sağlık kontrolü başarısız olunca yalnız hata verir, eski sürüme dönmez. Rollback'i sunucuda çalışan `deploy.sh` betiği yapar: çalışan image'ı not eder, yenisini dağıtır, sağlık kontrolü geçmezse eskisine döner.

İki betiği sunucuya kopyalayın:

```bash
scp -i ~/.ssh/novashop-key.pem labs/LAB-05/deploy.sh labs/LAB-05/rollback.sh ubuntu@$EC2_HOST:novashop-deploy/
```

Şu anda çalışan image'ı görün:

```bash
ssh -i ~/.ssh/novashop-key.pem ubuntu@$EC2_HOST docker inspect novashop-ui --format '{{.Config.Image}}'
```

Bilerek hatalı bir image dağıtın. `alpine:3.22` web sunucusu çalıştırmadığı için sağlık kontrolü geçemez:

```bash
ssh -i ~/.ssh/novashop-key.pem ubuntu@$EC2_HOST bash novashop-deploy/deploy.sh alpine:3.22
```

Çıktıda `Servis bekleniyor (1/15)...` satırlarından sonra `Otomatik Rollback başlatılıyor` ve `Rollback tamamlandı` yazmalıdır. Komut hata koduyla biter; bu beklenen sonuçtur.

Mağazanın eski sürümle yayında olduğunu doğrulayın:

```bash
curl -s http://$EC2_HOST:8888/actuator/health
```

Yanıtta `"status":"UP"` yazmalıdır.

<details><summary><strong>İsteğe bağlı: rollback.sh ile seçtiğiniz bir sürüme dönme</strong></summary>

Docker Hub'daki `novashop-ui` repository'sinden dönmek istediğiniz tag'i alın. `<DOCKERHUB_USERNAME>` ve `<TAG>` yerine kendi değerlerinizi yazın:

```bash
ssh -i ~/.ssh/novashop-key.pem ubuntu@$EC2_HOST bash novashop-deploy/rollback.sh <DOCKERHUB_USERNAME>/novashop-ui:<TAG>
```

Image adı vermezseniz betik `public.ecr.aws/aws-containers/retail-store-sample-ui:1.6.3` image'ına döner.

</details>

---

## Sorun Giderme

Bir secret'ı düzeltmek için listedeki kalem simgesine basıp değeri yeniden yapıştırın. Sonra başarısız çalışmayı açıp **Re-run all jobs** düğmesine (ya da **Re-run jobs** > **Re-run failed jobs**) basın.

![Çalışmayı yeniden başlatma düğmesi](images/13-yeniden-calistir.png)

| Log'daki hata | Neden | Çözüm |
|---|---|---|
| `The request signature we calculated does not match the signature you provided` | `AWS_SECRET_ACCESS_KEY` yanlış; çoğunlukla alana başka bir değer yapıştırılmıştır | Secret'ı güncelleyin, altyapı workflow'unu yeniden çalıştırın |
| `EC2_SSH_KEY secret'ı tanımlı değil` | Secret eklenmemiş ya da adı yanlış yazılmış | 4. adımdaki adla ekleyin, workflow'u yeniden çalıştırın |
| `unauthorized: incorrect username or password` | `DOCKERHUB_USERNAME` ya da `DOCKERHUB_TOKEN` yanlış, token'ın süresi dolmuş | Kullanıcı adını (e-posta değil) ve token'ı güncelleyin |
| Push sırasında `insufficient scopes` | Docker Hub token'ı yalnız okuma yetkili | **Read & Write** yetkili yeni token oluşturun |
| Deploy job'ında SSH `timeout` ya da `missing server host` | `EC2_HOST` boş ya da yanlış, sunucu durmuş | Variable'ı Public IP ile karşılaştırın; sunucuyu durdurup başlattıysanız IP değişmiştir |
| `ssh: handshake failed` ya da `Permission denied (publickey)` | `EC2_SSH_KEY`, AWS'deki `novashop-key` ile eşleşmiyor ya da `BEGIN`/`END` satırı eksik | Secret'ı aynı `.pem` dosyasından yeniden kopyalayın. Anahtarı değiştirdiyseniz Temizlik'teki sunucu ve key pair komutlarını uygulayıp 7. adımdan tekrarlayın |
| `docker: command not found` ya da `permission denied ... Docker daemon` | Dağıtım, sunucudaki kurulum bitmeden başlamış | 8. adımdaki `cloud-init status --wait` komutundan sonra workflow'u yeniden çalıştırın |
| `pull access denied` | Docker Hub'daki `novashop-ui` repository'si private; sunucu Docker Hub'a giriş yapmaz | Repository'yi **Public** yapın |
| `git push` sırasında `without workflow scope` | GitHub token'ında `workflow` yetkisi yok | Token'a `workflow` yetkisi ekleyin ([LAB-01](../LAB-01/README.md)) |
| Tarayıcıda sayfa açılmıyor, workflow yeşil | Adres `https` ile yazılmış ya da ağınız 8888 portunu engelliyor | `http://<EC2_HOST>:8888/` adresini kullanın, gerekirse başka bir ağdan deneyin |

---

## Temizlik

AWS kaynaklarını silmeden labı bırakmayın; ücret yazmaya devam eder.

Sunucunun instance ID'sini alın. Altyapı workflow'unu birden çok kez çalıştırdıysanız birden çok ID gelir; hepsi silinecek:

```bash
INSTANCE_ID=$(aws ec2 describe-instances --region us-east-1 --filters "Name=tag:Name,Values=novashop-docker-host" "Name=instance-state-name,Values=pending,running,stopping,stopped" --query "Reservations[].Instances[].InstanceId" --output text)
```

```bash
echo $INSTANCE_ID
```

`i-` ile başlayan en az bir ID görmelisiniz. Sunucuyu silin:

```bash
aws ec2 terminate-instances --region us-east-1 --instance-ids $INSTANCE_ID
```

Silinmesini bekleyin:

```bash
aws ec2 wait instance-terminated --region us-east-1 --instance-ids $INSTANCE_ID
```

Security group'u silin:

```bash
aws ec2 delete-security-group --region us-east-1 --group-name novashop-web-sg
```

Key pair'i silin (başka bir labda `novashop-key` kullanmaya devam edecekseniz atlayın):

```bash
aws ec2 delete-key-pair --region us-east-1 --key-name novashop-key
```

Geriye sunucu kalmadığını kontrol edin:

```bash
aws ec2 describe-instances --region us-east-1 --filters "Name=tag:Name,Values=novashop-docker-host" "Name=instance-state-name,Values=pending,running,stopping,stopped" --query "Reservations[].Instances[].InstanceId" --output text
```

Çıktı boş olmalıdır.

Workflow dosyalarını reponuzdan kaldırın:

```bash
git rm .github/workflows/infra-ec2.yml .github/workflows/deploy.yml
```

```bash
git commit -m "ci: LAB-05 workflow'larını kaldır"
```

```bash
git push origin main
```

GitHub'da **Settings > Secrets and variables > Actions** sayfasında beş secret'ı satırlarındaki çöp kutusu simgesiyle silin.

![Secret silme simgeleri](images/09-secret-silme.png)

**Variables** sekmesinde `AWS_REGION`, `EC2_USER` ve `EC2_HOST` variable'larını aynı şekilde silin. Sonraki labda kullanacağınız değerleri bırakabilirsiniz.

Docker Hub'da iki şeyi silin:

1. **Account settings > Personal access tokens** sayfasında `novashop-lab05` token'ını silin.
2. **Repositories > novashop-ui > Settings** sayfasında **Delete repository** ile repository'yi silin.

Private key'i başka bir labda kullanmayacaksanız silin:

```bash
rm -f ~/.ssh/novashop-key.pem
```
