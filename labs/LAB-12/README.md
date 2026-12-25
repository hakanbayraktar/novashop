# LAB-12 — İleri Terraform: Modül, Remote State, Import ve Drift

| Profil / Araçlar | Açık Portlar |
|---|---|
| Terraform 1.11+, `terraform-aws-modules/vpc/aws` 6.x, AWS provider 6.x, AWS CLI v2, AWS VPC ve S3 | — |

---

## Amaç

- Terraform Registry'deki hazır bir modülü kullanmak ve sürümleri sabitlemek.
- State'i S3'te tutmak ve aynı anda iki çalıştırmayı S3 kilidiyle engellemek.
- Elle açılmış bir kaynağı `import` ile state'e almak, elle yapılan değişikliği (drift) yakalayıp düzeltmek.
- Bir kaynağı silip yeniden oluşturmadan `moved` ile yeniden adlandırmak.

---

## Ön Koşullar

- [LAB-02](../LAB-02/README.md) tamamlanmış olmalı: `init`, `plan`, `apply`, `destroy` komutlarını biliyor olmalısınız.
- Terraform 1.11 ya da üstü ve AWS CLI v2 kurulu olmalı ([LAB-00](../LAB-00-PLATFORM-SETUP/README.md)).
- `aws configure` ile ayarlanmış, VPC, security group ve S3 bucket oluşturabilen bir IAM kullanıcısı.
- `us-east-1` bölgesinde bir VPC daha açacak kota (varsayılan sınır 5 VPC).

Bu lab VPC, subnet, Internet Gateway, security group ve küçük bir S3 bucket açar. Sunucu, NAT Gateway ve veritabanı açmaz; ücret yalnız S3'teki birkaç KB için yazar. Yine de sonunda [Temizlik](#temizlik) bölümünü uygulayın.

---

## Mimari ve Çalışma Modeli

```mermaid
flowchart LR
    You([Siz]) -->|terraform| TF[Terraform]
    REG[Terraform Registry] -->|vpc modülü ve AWS provider| TF
    TF <-->|state ve kilit| S3[(S3 bucket<br/>terraform.tfstate<br/>terraform.tfstate.tflock)]
    TF -->|oluşturur| VPC[VPC 10.12.0.0/16<br/>2 public subnet]
    CLI([AWS CLI]) -->|elle açar ve değiştirir| SG[Security group]
    TF -->|import, plan, apply| SG
    SG --- VPC
```

| Kavram | Anlamı |
|---|---|
| Modül | Hazır yazılmış, parametre alan Terraform kodu |
| State | Koddaki adreslerle AWS'deki kaynakların eşlemesi |
| State kilidi | State'i aynı anda tek bir çalıştırmanın kullanmasını sağlayan dosya |
| Drift | AWS'deki gerçek durumun koddan farklılaşması |

---

## Adım Adım Uygulama Rehberi

### 1. Lab klasörüne geçin

```bash
cd ~/novashop
```

```bash
cd labs/LAB-12
```

```bash
terraform version
```

Sürüm `v1.11` ya da daha yeni olmalıdır.

```bash
aws sts get-caller-identity
```

Kendi IAM kullanıcınızın ARN'ini görmelisiniz.

### 2. State için S3 bucket açın

State dosyasını saklayacak bucket'ı Terraform'dan önce siz açarsınız; backend henüz olmayan bir bucket'ı kullanamaz. Bucket adı bütün AWS'de benzersiz olmalıdır, bu yüzden adın sonuna hesap numaranız eklenir:

```bash
STATE_BUCKET="novashop-lab12-tfstate-$(aws sts get-caller-identity --query Account --output text)"
```

```bash
aws s3api create-bucket --bucket "$STATE_BUCKET" --region us-east-1
```

Yanıtta bucket adı görünür. Eski state sürümlerine dönebilmek için versiyonlamayı açın; bu komut çıktı vermez:

```bash
aws s3api put-bucket-versioning --bucket "$STATE_BUCKET" --versioning-configuration Status=Enabled
```

### 3. Kodu okuyun

```bash
cat versions.tf
```

`backend "s3"` bloğundaki `use_lockfile = true`, kilidi S3'te bir dosya olarak tutar. Ayrı bir DynamoDB tablosu gerekmez. `version = "~> 6.0"`, 6.x sürümlerine izin verir, 7.0'a geçmez.

```bash
cat main.tf
```

VPC, subnet, Internet Gateway ve route table'ları tek tek yazmak yerine Registry'deki `terraform-aws-modules/vpc/aws` modülüne birkaç parametre verilir.

```bash
cat outputs.tf
```

Modülün değerlerine `module.vpc.<çıktı adı>` ile erişilir.

### 4. Başlatın ve sürümleri inceleyin

```bash
terraform init -backend-config="bucket=$STATE_BUCKET"
```

Çıktıda `Successfully configured the backend "s3"!`, indirilen modülün sürümü ve `Terraform has been successfully initialized!` görünür.

```bash
cat .terraform.lock.hcl
```

Lock dosyası seçilen **provider** sürümünü (`version`) ve paketin özetlerini (`hashes`) kaydeder. Sonraki `init` aynı sürümü kurar. Sürümü yükseltmek için `terraform init -upgrade` gerekir. Gerçek projede bu dosya Git'e eklenir.

Lock dosyası modül sürümünü kaydetmez. İndirilen modül sürümünü görün:

```bash
cat .terraform/modules/modules.json
```

`Key` değeri `vpc` olan kayıtta `6.` ile başlayan bir `Version` görürsünüz. Modülün hiç değişmemesini istiyorsanız `main.tf` içine tek bir sürüm (`version = "6.x.y"`) yazarsınız.

### 5. Altyapıyı kurun ve kilidi görün

Bu adımda iki terminal kullanacaksınız. **Birinci terminalde** apply başlatın:

```bash
terraform apply
```

Plan `Plan: 11 to add, 0 to change, 0 to destroy.` ile biter ve `Enter a value:` sorusu gelir. **Henüz cevap vermeyin.** Terraform şu anda state kilidini tutuyor.

**İkinci bir terminal** açın ve lab klasörüne geçin:

```bash
cd ~/novashop/labs/LAB-12
```

Aynı state için plan isteyin:

```bash
terraform plan
```

Komut `Error: Error acquiring the state lock` hatasıyla durur. `Lock Info` altında kilidin ID'si, yolu, sahibi ve zamanı yazar.

Kilit dosyasını S3'te görün:

```bash
aws s3 ls "s3://novashop-lab12-tfstate-$(aws sts get-caller-identity --query Account --output text)/lab12/"
```

`terraform.tfstate.tflock` dosyası listelenir.

**Birinci terminale** dönün, `yes` yazıp Enter'a basın. `Apply complete! Resources: 11 added, 0 changed, 0 destroyed.` yazmalıdır. İkinci terminali kapatabilirsiniz.

```bash
aws s3 ls "s3://$STATE_BUCKET/lab12/"
```

Artık yalnız `terraform.tfstate` vardır; kilit apply bitince kalkar.

```bash
terraform state list
```

Bütün adresler `module.vpc.` ile başlar.

### 6. İkinci apply'ın bir şey değiştirmediğini görün

```bash
terraform apply
```

`No changes. Your infrastructure matches the configuration.` ve `Resources: 0 added, 0 changed, 0 destroyed.` yazmalıdır. Kod, state ve AWS aynı olduğu için onay sorusu da gelmez.

### 7. Elle açılmış bir kaynağı içeri alın

Bir ekip arkadaşınızın konsoldan security group açtığını düşünün. Aynısını AWS CLI ile yapın.

```bash
VPC_ID=$(terraform output -raw vpc_id)
```

```bash
SG_ID=$(aws ec2 create-security-group --region us-east-1 --group-name novashop-lab12-app --description "LAB-12 uygulama security group" --vpc-id "$VPC_ID" --tag-specifications 'ResourceType=security-group,Tags=[{Key=Name,Value=novashop-lab12-app}]' --query GroupId --output text)
```

```bash
aws ec2 authorize-security-group-ingress --region us-east-1 --group-id "$SG_ID" --protocol tcp --port 80 --cidr 10.12.0.0/16
```

Yanıtta `"Return": true` yazar. Terraform bu grubu bilmiyor. Koddaki karşılığını ve `import` bloğunu inceleyin:

```bash
cat starter/sg.tf
```

```bash
cat starter/import.tf
```

İki dosyayı çalışma klasörüne kopyalayın:

```bash
cp starter/sg.tf starter/import.tf .
```

Security group ID'sini değişken dosyasına yazın:

```bash
echo "manual_sg_id = \"$SG_ID\"" > lab.auto.tfvars
```

```bash
terraform plan
```

Planın sonunda `Plan: 1 to import, 0 to add, 1 to change, 0 to destroy.` yazar. `0 to add`, yeni kaynak açılmayacağını gösterir. Tek değişiklik, elle açılan grupta olmayan `Project` ve `Lab` tag'lerinin eklenmesidir (`revoke_rules_on_delete` yalnız state'te tutulan bir ayardır). `to destroy` ya da `must be replaced` görseydiniz kod gerçek kaynakla uyuşmuyor demekti.

```bash
terraform apply
```

`yes` yazın. `Apply complete! Resources: 1 imported, 0 added, 1 changed, 0 destroyed.` yazmalıdır. Import bir kez yapılır; `import` bloğunu ve değişken dosyasını silin:

```bash
rm import.tf lab.auto.tfvars
```

```bash
terraform plan
```

`No changes.` yazmalıdır. Grup artık Terraform'un yönetimindedir.

### 8. Drift'i yakalayın ve düzeltin

Birinin SSH portunu herkese açtığını varsayın:

```bash
SG_ID=$(aws ec2 describe-security-groups --region us-east-1 --filters Name=group-name,Values=novashop-lab12-app --query "SecurityGroups[0].GroupId" --output text)
```

```bash
aws ec2 authorize-security-group-ingress --region us-east-1 --group-id "$SG_ID" --protocol tcp --port 22 --cidr 0.0.0.0/0
```

```bash
terraform plan
```

`aws_security_group.manual will be updated in-place` satırını görürsünüz ve plan `Plan: 0 to add, 1 to change, 0 to destroy.` ile biter. `ingress` listesinde 22 portlu kural yalnız `-` ile görünür: silinecektir. 80 portlu kural hem `-` hem `+` ile yazılır; Terraform bu listeyi bütün olarak karşılaştırır, 80 portu kalır.

```bash
terraform apply
```

`yes` yazın. Açık kalan portları AWS'den sorun:

```bash
aws ec2 describe-security-groups --region us-east-1 --group-ids "$SG_ID" --query "SecurityGroups[0].IpPermissions[].FromPort" --output text
```

Yalnız `80` yazmalıdır. Terraform bunu kuralları `ingress` bloklarıyla grubun içinde tanımladığınız için yakalar: listede olmayan kural fazlalıktır.

### 9. Kaynağı yeniden adlandırın

`manual` adı artık doğru değil. Koddaki adı `app` yapın:

```bash
sed -i 's/"aws_security_group" "manual"/"aws_security_group" "app"/' sg.tf
```

```bash
terraform plan
```

`Plan: 1 to add, 0 to change, 1 to destroy.` yazar: Terraform eski adresi silinmiş, yeni adresi eklenmiş sayar. **Bu planı uygulamayın.** `moved` bloğuyla iki adresin aynı kaynak olduğunu bildirin:

```bash
cat starter/moved.tf
```

```bash
cp starter/moved.tf .
```

```bash
terraform plan
```

`aws_security_group.manual has moved to aws_security_group.app` satırı ve `Plan: 0 to add, 0 to change, 0 to destroy.` görünür.

```bash
terraform apply
```

`yes` yazın. Yalnız state'teki adres değişir:

```bash
terraform state list
```

Listede `aws_security_group.app` vardır, `aws_security_group.manual` yoktur.

---

## Sorun Giderme

| Hata | Neden | Çözüm |
|---|---|---|
| `Error acquiring the state lock` (tek terminal açıkken) | Yarıda kesilen bir komut kilidi bırakmış | Başka çalıştırma olmadığından emin olun, `terraform force-unlock <LOCK_ID>` çalıştırın |
| `Backend initialization required` | `init` yapılmamış ya da bucket adı boş | `STATE_BUCKET` komutunu yeniden çalıştırıp 4. adımdaki `init` komutunu uygulayın |
| `VpcLimitExceeded` | Bölgedeki VPC kotası dolu | Kullanmadığınız bir VPC'yi silin ya da kota artışı isteyin |
| `terraform destroy` sırasında VPC için `DependencyViolation` | 7. adımda açılan security group henüz state'e alınmamış | `aws ec2 delete-security-group --region us-east-1 --group-id <SG_ID>` ile silip `terraform destroy` komutunu yeniden çalıştırın |
| `InvalidGroup.Duplicate` | Aynı adda security group bu VPC'de zaten var | O grubu kullanın ya da silip 7. adımı tekrarlayın |

---

## Temizlik

Lab klasöründe olduğunuzdan emin olun:

```bash
cd ~/novashop/labs/LAB-12
```

İçeri aldığınız security group dahil her şeyi silin:

```bash
terraform destroy
```

`yes` yazın. `Destroy complete! Resources: 12 destroyed.` yazmalıdır.

State bucket'ı Terraform'un yönetiminde değildir. Versiyonlu olduğu için önce bütün nesne sürümlerini silin:

```bash
STATE_BUCKET="novashop-lab12-tfstate-$(aws sts get-caller-identity --query Account --output text)"
```

```bash
aws s3api list-object-versions --bucket "$STATE_BUCKET" --query '[Versions,DeleteMarkers][][].[Key,VersionId]' --output text | while read -r KEY VERSION; do [ "$KEY" = "None" ] || aws s3api delete-object --bucket "$STATE_BUCKET" --key "$KEY" --version-id "$VERSION" >/dev/null; done
```

```bash
aws s3api delete-bucket --bucket "$STATE_BUCKET" --region us-east-1
```

Kopyaladığınız dosyaları, indirilen modülü ve provider'ı silin:

```bash
rm -rf sg.tf moved.tf .terraform .terraform.lock.hcl
```

Geriye VPC ve bucket kalmadığını kontrol edin:

```bash
aws ec2 describe-vpcs --region us-east-1 --filters Name=tag:Lab,Values=LAB-12 --query "Vpcs[].VpcId" --output text
```

```bash
aws s3api list-buckets --query "Buckets[?starts_with(Name, 'novashop-lab12-')].Name" --output text
```

İki komutun çıktısı da boş olmalıdır.
