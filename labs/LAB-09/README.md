# LAB-09-ARGOCD-GITOPS — Argo CD ile GitOps Sürekli Dağıtımı, Drift Düzeltme ve Geri Alma

| Seviye | Profil / Araçlar | Açık Portlar |
|---|---|---|
| Orta - İleri | Kind K8s, Argo CD, Helm, GitOps | 18082 / 8080 (Argo CD), 19001 / 8888 (UI) |

---

### Amaç

Kubernetes kümesi üzerinde Argo CD GitOps operatörünü kurarak; Git reposunu "Tek Doğruluk Kaynağı" (Single Source of Truth) olarak tanımlamak, bildirimsel (declarative) NovaShop uygulamalarını otomatik senkronizasyonla dağıtmak, canlı kümedeki manuel sapmaları (Drift) otomatik düzeltmek (Self-Healing) ve Git geçmişi üzerinden güvenli geri alma (Rollback) sürecini doğrulamak.

---

### Kazanımlar

- GitOps felsefesini (Git tabanlı bildirimsel altyapı ve uygulama yönetimi) uygulamalı olarak kavramak.
- Kubernetes kümesi içerisine Argo CD sunucusunu ve CRD (Custom Resource Definition) bileşenlerini kurmak.
- Argo CD `Application` kaynağı tanımlayarak Git deposundaki Helm/Kustomize manifestolarını canlı kümeye bağlamak.
- Küme üzerinde yapılan izinsiz manuel değişiklikleri (Configuration Drift) tespit edip otomatik olarak Git kaynağına senkronize eden Self-Healing mekanizmasını test etmek.
- GitOps yaklaşımında rollback işleminin doğrudan Git commit'i geri alarak (`git revert`) nasıl işletildiğini kanıtlamak.

---

### Ön koşullar

- **Çalışan Kubernetes Kümesi:** Kind veya bulut üzerinde Kubernetes kümesi (`kubectl get nodes` erişilebilir olmalıdır).
  - *Eğer küme henüz başlatılmadıysa:*
    ```bash
    bash scripts/setup-kind-cluster.sh
    ```
- **Yüklü Araçlar:** `kubectl`, `helm` v3+, Git, `curl`.
- **Kaynak Gereksinimi:** En az 2 vCPU, 4 GB boş RAM.

---

### Mimari

```mermaid
graph TD
    Developer([Geliştirici / GitOps Operatörü]) -->|git push / revert| GitRepo[(GitLab / GitHub Reposu<br/>Tek Doğruluk Kaynağı)]

    subgraph Kubernetes Cluster: novashop-cluster
        subgraph Argo CD Control-Plane
            ArgoController[Argo CD Application Controller]
            ArgoServer[Argo CD API & Web UI :18082]
            ArgoRepoServer[Argo CD Repo Server]
        end

        subgraph NovaShop Namespace: novashop
            UI_Deployment[Deployment: novashop-ui]
            UI_Pods[Podlar: novashop-ui-xxx]
        end

        ArgoController -->|Sürekli İzleme & Senkronizasyon| GitRepo
        ArgoController -->|Reconciliation / Self-Healing| UI_Deployment
        UI_Deployment --> UI_Pods
    end

    ManualIntervention([Manuel kubectl Değişikliği / Drift]) -.->|İzinsiz Müdahale!| UI_Deployment
    ArgoController ==>|Drift Tespit Edildi -> Geri Al!| UI_Deployment
```

---

### Ortam Değişkenleri ve Parametreler

| Parametre | Açıklama | Örnek Değer |
|---|---|---|
| `<ARGOCD_PASSWORD>` | Argo CD admin arayüzü şifresi | Güvenli parola |
| `<REPO_URL>` | GitOps manifestolarını barındıran repo adresi | `https://github.com/hakanbayraktar/novashop.git` |
| `<TARGET_NAMESPACE>` | Uygulama hedef isim alanı | `novashop` |

---

### Adımlar

Komutlar proje kök klasöründe çalışır:

```bash
cd ~/novashop
```

#### 1. Argo CD'yi Kubernetes Kümesine Kurma

**Seçenek 1: tek komutla kurulum**

Betik Argo CD'yi kurar, eski `novashop-ui` servisini temizler, Application'ı uygular ve `18082` port yönlendirmesini başlatır. Bu seçenekte 2. adımdaki `port-forward` komutunu ve 3. adımı atlayın.

```bash
bash scripts/deploy-argocd.sh
```

**Seçenek 2: adım adım kurulum**

Argo CD için namespace açın:

```bash
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
```

Resmi kurulum manifestosunu uygulayın. CRD'ler 256 KB sınırını aştığı için `--server-side` kullanılır:

```bash
kubectl apply --server-side --force-conflicts -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/v3.6.7/manifests/install.yaml
```

Sunucunun hazır olmasını bekleyin (yaklaşık 2 dakika):

```bash
kubectl wait --for=condition=available --timeout=300s deployment/argocd-server -n argocd
```
*Beklenen çıktı:* `deployment.apps/argocd-server condition met`.

---

#### 2. Başlangıç Yönetici Parolasını Alma ve Erişim Seçenekleri

Argo CD web paneline erişmek için başlangıç admin şifresini çekin:

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d; echo
```

##### Model A: Doğrudan Port-Forward (Cockpit & Yerel Port 18082)
```bash
# Cockpit Nginx proxy ve doğrudan yerel erişim için port 18082'yi dinleyin:
kubectl port-forward svc/argocd-server -n argocd 18082:443 --address 0.0.0.0 > /dev/null 2>&1 &
```
Tarayıcınızdan `https://localhost:18082` veya `https://<SUNUCU_IP>:18082` adresine gidin. **Username** (1) alanına `admin`, **Password** (2) alanına yukarıdaki parolayı yazıp **Sign In** (3) deyin.

![Argo CD girişi](images/01-argocd-giris.png)

##### Model B: DNS ve SSL ile Erişim
Nginx ters vekili `18082` portunu dış dünyaya taşır:
`https://<SUBDOMAIN>-argocd.<DOMAIN_NAME>` üzerinden güvenli HTTPS ile doğrudan erişebilirsiniz.

---

#### 3. Argo CD Application Kaynağını Tanımlama ve Çakışmaları Temizleme

LAB-06'da yapılan manuel Helm kurulumunun NodePort `30080` portunu kilitlemesini önlemek için önce eski manuel servisi temizleyin:

```bash
helm uninstall novashop -n novashop 2>/dev/null || true
```

```bash
kubectl delete svc novashop-ui -n novashop --ignore-not-found
```

Ardından hazır GitOps manifestosunu uygulayın:

```bash
kubectl apply -f deploy/gitops/application.yaml
```

*Açıklama:*
- `automated.selfHeal: true`: Canlı kümedeki manuel değişiklikleri otomatik olarak tespit edip Git deposundaki durumla ezer.
- `automated.prune: true`: Git'ten silinen bir kaynağı canlı kümeden de otomatik siler.

---

#### 4. Senkronizasyon Durumunu Doğrulama

Argo CD'nin Git'teki manifestoları kümeye uygulamasını bekleyin:

```bash
kubectl wait --for=jsonpath='{.status.sync.status}'=Synced --timeout=600s application/novashop-ui-gitops -n argocd
```

Pod'ların hazır olmasını bekleyin. 2 CPU'lu bir sunucuda image'ların çekilmesi ve Java servislerinin açılması yaklaşık 5 dakika sürer.

```bash
kubectl wait --for=jsonpath='{.status.health.status}'=Healthy --timeout=900s application/novashop-ui-gitops -n argocd
```

Uygulamanın durumuna bakın:

```bash
kubectl get application novashop-ui-gitops -n argocd -o wide
```
*Beklenen çıktı:*
```text
NAME                 SYNC STATUS   HEALTH STATUS   REVISION   PROJECT
novashop-ui-gitops   Synced        Healthy         ...        default
```

Arayüzde **Applications** ekranında `novashop-ui-gitops` kartını (1) açın; kartta `Healthy` ve `Synced` yazar.

![Applications listesi](images/02-applications.png)

Uygulama ekranında üstteki `APP HEALTH` ve `SYNC STATUS` alanları (1) durumu, ağaç ise Git'ten oluşturulan kaynakları (2) gösterir.

![Uygulama ağacı](images/03-uygulama-agaci.png)

---

#### 5. Configuration Drift ve Self-Healing Testi

Git'te 1 olan replica sayısını elle 5 yapın:

```bash
kubectl scale deployment novashop-ui -n novashop --replicas=5
```

Argo CD'nin değeri geri almasını bekleyin:

```bash
kubectl wait --for=jsonpath='{.spec.replicas}'=1 --timeout=120s deployment/novashop-ui -n novashop
```

```bash
kubectl rollout status deployment/novashop-ui -n novashop --timeout=180s
```

Deployment'ın durumuna bakın:

```bash
kubectl get deployment novashop-ui -n novashop
```
*Beklenen çıktı (`AGE` sizde farklı olur):*
```text
NAME          READY   UP-TO-DATE   AVAILABLE   AGE
novashop-ui   1/1     1            1           5m
```

`selfHeal: true` olduğu için Argo CD sapmayı görür ve replica sayısını Git'teki değere döndürür. Arayüzde uygulama ekranındayken **SYNC STATUS** (1) düğmesine tıklayın.

![Sync Status düğmesi](images/04-sync-status.png)

Açılan panelde `INITIATED BY` satırında `automated sync policy` (2) yazar; son senkronizasyonu kimse elle başlatmamıştır.

![Self-heal sonrası senkronizasyon](images/05-self-heal.png)

---

#### 6. GitOps Yöntemiyle Rollback (Geri Alma)

GitOps'ta geri alma `kubectl rollout undo` ile değil, Git commit'ini geri alarak yapılır. Bu adım Git'e yazar; bunun için **kendi GitHub fork'unuz gerekir** (sunucu testi yapılmadı).

GitHub'da `hakanbayraktar/novashop` reposunu fork edin ve fork'u ayrı bir klasöre klonlayın:

```bash
git clone https://github.com/<KULLANICI>/novashop.git ~/novashop-fork
```

```bash
cd ~/novashop-fork
```

Yeni bir sunucuda Git kimliği tanımlı değildir; commit için tanımlayın:

```bash
git config user.name "<Ad Soyad>"
```

```bash
git config user.email "<E-posta>"
```

Application'ı fork'unuza yönlendirin:

```bash
sed -i 's#hakanbayraktar/novashop#<KULLANICI>/novashop#' deploy/gitops/application.yaml
```

```bash
kubectl apply -f deploy/gitops/application.yaml
```

UI replica sayısını 2 yapın:

```bash
sed -i '/^ui:/,/replicaCount:/ s/replicaCount: 1/replicaCount: 2/' charts/novashop/values.yaml
```

```bash
git commit -am "ui replica 2"
```

```bash
git push origin main
```

Argo CD repoyu yaklaşık 3 dakikada bir okur:

```bash
kubectl wait --for=jsonpath='{.spec.replicas}'=2 --timeout=600s deployment/novashop-ui -n novashop
```

Şimdi değişikliği geri alın:

```bash
git revert HEAD --no-edit
```

```bash
git push origin main
```

```bash
kubectl wait --for=jsonpath='{.spec.replicas}'=1 --timeout=600s deployment/novashop-ui -n novashop
```

```bash
cd ~/novashop
```

Kimin, ne zaman geri alma yaptığı Git geçmişinde kalır.

---

#### 7. Otomatik Laboratuvar Doğrulama Betiğini Çalıştırma

ArgoCD Application yapılandırmasını (selfHeal, prune, namespace) otomatik test betiği ile doğrulayın:

```bash
bash scripts/verify/verify-lab-09.sh
```
*Beklenen çıktı:*
```text
=== [LAB-09] ArgoCD GitOps Doğrulama Başlatılıyor ===
✅ ArgoCD Application manifesti bulundu: /home/<KULLANICI_ADI>/novashop/deploy/gitops/application.yaml
✅ Otomatik drift düzeltme (selfHeal: true) aktif.
✅ Yetim kaynak temizleme (prune: true) aktif.
✅ Hedef kubernetes namespace: novashop.
=== [LAB-09] ArgoCD GitOps Doğrulama Tamamlandı ===
```

---

### Troubleshooting

#### Senaryo 1: Argo CD `ComparisonError: repository not found`
- **Belirti:** Application durumu `Unknown` veya `ComparisonError` veriyor.
- **Muhtemel Neden:** Git repo URL'sinin yanlış yazılması veya private repo için SSH anahtarı/token tanımlanmamış olması.
- **Güvenli Çözüm:** Reponun public olduğunu teyit edin veya private repo için `argocd repo add` ile erişim belirteci ekleyin.

#### Senaryo 2: Application `OutOfSync` Durumunda Takılı Kalıyor
- **Belirti:** Durum sarı renkte `OutOfSync` olarak görünüyor ve otomatik senkronize olmuyor.
- **Teşhis:** `kubectl describe application novashop-ui-gitops -n argocd`.
- **Güvenli Çözüm:** Senkronizasyon hatasına neden olan geçersiz manifesto parametresini düzeltip manuel senkronizasyon tetikleyin: `argocd app sync novashop-ui-gitops`.

---

### Güvenlik Notu

1. **Küme Erişiminin Kısıtlanması:**
   - GitOps devreye girdikten sonra geliştiricilere doğrudan kümeye erişim (`cluster-admin`) yetkisi verilmez; tüm değişiklikler Pull Request üzerinden Git onaylarıyla yürütülür.
2. **Kendi Kendini Onarma (Self-Healing):**
   - Kümede manuel olarak açılan arka kapılar veya yetkisiz müdahaleler Argo CD tarafından anında ezilir.

---

### Pratik Uygulama Görevi

Temizlik'ten önce, 6. adımdaki fork'unuzda uygulayın:

1. `~/novashop-fork` klasöründeki `charts/novashop/values.yaml` dosyasında `ui.replicaCount` değerini `1`'den `2`'ye çıkarıp commit ve push edin.
2. Argo CD arayüzünde uygulamanın otomatik senkronize oluşunu ve UI pod sayısının 2'ye yükseldiğini gözlemleyin.

---

### Temizlik

Application'ı silin; finalizer, oluşturduğu kaynakları da siler:

```bash
kubectl delete application novashop-ui-gitops -n argocd
```

Port yönlendirmesini kapatın:

```bash
pkill -f "port-forward svc/argocd-server"
```

Argo CD'yi, CRD ve ClusterRole'leriyle birlikte kaldırın:

```bash
kubectl delete -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/v3.6.7/manifests/install.yaml
```

```bash
kubectl delete namespace argocd novashop
```

6. adımı uyguladıysanız fork klasörünü silin:

```bash
rm -rf ~/novashop-fork
```
