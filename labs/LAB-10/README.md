# LAB-10 — Prometheus, Grafana, Alertmanager ve SLO

## Amaç

- NovaShop servislerinin metriklerini Prometheus ile toplamak, Grafana'da pano ve alarm kurmak.
- RED (istek hızı, hata, gecikme) ve USE (CPU, bellek) metriklerini PromQL ile sorgulamak.
- SLO ve hata bütçesini Grafana kadranında izlemek; kontrollü 500 hatasıyla bütçeyi tüketmek.
- OTel Collector ve Jaeger ile dağıtık izleri incelemek.

## Ön Koşullar

- Docker ve Docker Compose v2, `kind`, `kubectl`, `helm`, `jq`, `python3`.
- Komutlar repo kökünden çalıştırılır (`cd ~/novashop`).

Trafik ve iz üreten Python betikleri `requests` modülünü kullanır; kurun:

```bash
sudo apt-get install -y python3-requests
```

**Port uyarısı:** Bu lab aşağıdaki host portlarını kullanır; başka bir lab veya container bu portları tutuyorsa ilgili adım başlamaz.

| Port | Servis | Erişim |
|---|---|---|
| 13000 | Grafana | Tarayıcı (alan adı yuvası) |
| 19090 | Prometheus | Tarayıcı (alan adı yuvası) |
| 16686 | Jaeger UI | Yalnızca sunucu içi (`127.0.0.1`); tarayıcıdan SSH tüneliyle |
| 4466 | OTel Collector (OTLP HTTP) | Yalnızca sunucu içi (`127.0.0.1`) |
| 30080-30085 | Kind NodePort'ları (NovaShop servisleri) | Sunucu içi; Prometheus bu portlardan metrik çeker |

Portların boş olduğunu kontrol edin; doluysa portu tutan süreç görünür, boşsa `Portlar boş` yazar:

```bash
ss -ltnp | grep -E ':(13000|19090|16686|4466|3008[0-5]) ' || echo "Portlar boş"
```

Doluysa portu tutan container'ı bulun ve durdurun (ör. 13000 ve 19090'ı başka bir Kind cluster'ı tutuyorsa o cluster'ın node container'ları):

```bash
docker ps --format '{{.Names}}\t{{.Ports}}' | grep -E ':(13000|19090|16686|4466|3008[0-5])->' || echo "Portları tutan container yok"
```

Sunucuda `k8s-labs` Kind cluster'ı çalışıyorsa 13000 ve 19090 portlarını kendi izleme lab'ı için tutar. LAB-10 bitene kadar node container'larını durdurun (Temizlik adımında geri başlatılır); cluster yoksa komut bir şey yapmaz:

```bash
docker ps --format '{{.Names}}' | grep -qx k8s-labs-control-plane && docker stop k8s-labs-control-plane k8s-labs-worker k8s-labs-worker2 || echo "k8s-labs çalışmıyor"
```

Kind node'larının `Too many open files` hatası vermemesi için inotify sınırını yükseltin (kalıcıdır):

```bash
sudo sysctl -w fs.inotify.max_user_instances=512
```

```bash
printf 'fs.inotify.max_user_instances = 512\n' | sudo tee /etc/sysctl.d/99-novashop-kind.conf >/dev/null
```

<details>
<summary><strong>İsteğe bağlı: 8 GiB swap</strong></summary>

Bellek az olan makinelerde disk üzerinde ek bellek alanı açar; RAM'in yerine geçmez. `/swapfile` yoksa oluşturur ve kalıcı yapar:

```bash
if ! swapon --show=NAME | grep -qx '/swapfile'; then
  [ -e /swapfile ] || sudo fallocate -l 8G /swapfile
  sudo chmod 600 /swapfile
  sudo mkswap /swapfile
  sudo swapon /swapfile
fi
grep -qF '/swapfile none swap sw 0 0' /etc/fstab || echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
free -h
```

</details>

## Mimari

[![LAB-10 gözlemlenebilirlik mimarisi](architecture-lab10.jpg)](architecture-lab10.jpg)

NovaShop servisleri Kind cluster'ında NodePort ile açılır; Prometheus (Docker Compose) bu portlardan, Node Exporter'dan ve cAdvisor'dan metrik toplar. Grafana panoları Prometheus'tan beslenir, alarmlar Alertmanager'a gider. Dağıtık izler OTel Collector üzerinden Jaeger'a ulaşır.

| Servis | Teknoloji | NodePort | Metrik endpoint'i | RED metrikleri |
|---|---|:---:|---|---|
| `novashop-ui` | Java 25 / Spring Boot | 30080 | `/actuator/prometheus` | `http_server_requests_seconds_*` |
| `novashop-catalog` | Go / Gin | 30081 | `/metrics` | `gin_requests_total`, `gin_request_duration_seconds_*` |
| `novashop-cart` | Java 25 / Spring Boot | 30082 | `/actuator/prometheus` | `http_server_requests_seconds_*` |
| `novashop-orders` | Java 25 / Spring Boot | 30083 | `/actuator/prometheus` | `http_server_requests_seconds_*` |
| `novashop-checkout` | Node.js / NestJS | 30085 | `/metrics` | HTTP metriği yok; yalnızca süreç metrikleri ve `up` |

## Adım Adım Uygulama Rehberi

### 1. Kind cluster ve NovaShop servisleri

`novashop-cluster` adlı Kind cluster'ını oluşturun; NodePort'lar (30080-30085) bu cluster'ın config dosyasında host'a açılır. Cluster zaten varsa komut atlanır:

```bash
cd ~/novashop
```

```bash
kind get clusters | grep -qx novashop-cluster || kind create cluster --config deploy/k8s/kind-cluster-config.yaml
```

`kubectl`'i bu cluster'a yönlendirin:

```bash
kubectl config use-context kind-novashop-cluster
```

Node'lar `Ready` olana kadar bekleyin; Helm kurulumu ancak node'lar hazırsa başarılı olur:

```bash
kubectl wait --for=condition=Ready nodes --all --timeout=5m
```

```bash
kubectl get nodes
```

Beş servisi Helm ile kurun; pod'lar hazır olana kadar en çok 10 dakika bekler:

```bash
helm upgrade --install novashop charts/novashop --namespace novashop --create-namespace --wait --timeout 10m
```

Pod'ların `Running` olduğunu kontrol edin:

```bash
kubectl get pods -n novashop
```

*Beklenen:* `novashop-ui`, `novashop-catalog`, `novashop-cart`, `novashop-orders`, `novashop-checkout` pod'ları `1/1 Running`.

### 2. Gözlemlenebilirlik yığınını başlatma

Grafana admin parolası `.env` dosyasında tutulur. Dosya yoksa örnekten oluşturup rastgele parola yazar; dosyayı yalnızca sizin okuyabileceğiniz hale getirir:

```bash
[ -f .env ] || { cp config/project.env.example .env; sed -i "s|^GRAFANA_ADMIN_PASSWORD=.*|GRAFANA_ADMIN_PASSWORD=$(openssl rand -hex 24)|" .env; }
```

```bash
chmod 600 .env
```

Compose yapılandırmasının hatasız oluştuğunu kontrol edin (birleşik YAML çıktısı basar):

```bash
bash scripts/compose-observability.sh config >/dev/null && echo "Yapılandırma geçerli"
```

Prometheus, Grafana, Alertmanager, Jaeger, OTel Collector, Node Exporter ve cAdvisor'ı başlatın; komut container'lar sağlıklı olana kadar bekler:

```bash
bash scripts/compose-observability.sh up
```

Container'ları listeleyin:

```bash
bash scripts/compose-observability.sh ps
```

*Beklenen:* `novashop-prometheus`, `novashop-grafana`, `novashop-alertmanager`, `novashop-jaeger`, `novashop-otel-collector`, `novashop-node-exporter`, `novashop-cadvisor` çalışır durumda.

### 3. Prometheus hedeflerini doğrulama

Prometheus'un hangi hedeflerden metrik çektiğini ve durumlarını API ile listeleyin:

```bash
curl -s http://localhost:19090/api/v1/targets | jq -r '.data.activeTargets[] | "\(.labels.job): \(.health)"' | sort
```

*Beklenen:*

```text
cadvisor: up
node-exporter: up
novashop-cart: up
novashop-catalog: up
novashop-checkout: up
novashop-orders: up
novashop-ui: up
otel-collector: up
prometheus: up
```

Aynı listeyi arayüzde görmek için Prometheus adresini yazdırın, tarayıcıda açın ve üst menüden **Status > Target health**'a tıklayın:

```bash
echo "http://$(curl -s ifconfig.me):19090"
```

### 4. Trafik üretme

Panolarda veri olması için UI'ya sürekli istek gönderen simülatörü arka planda başlatın. `--es-url ""` Elasticsearch'e log göndermeyi kapatır (bu lab'da gerekmez), `--otel-url` izleri OTel Collector'ın 4466 portuna yollar; çıktı `/tmp/novashop-traffic.log` dosyasına yazılır:

```bash
nohup python3 -u scripts/simulate-traffic.py --continuous --ui-url http://localhost:30080 --es-url "" --otel-url http://localhost:4466/v1/traces > /tmp/novashop-traffic.log 2>&1 &
```

Simülatör ilk satırları yazana kadar bekleyin:

```bash
until [ "$(wc -l < /tmp/novashop-traffic.log)" -ge 5 ]; do sleep 1; done
```

Son satırlarda atılan istekleri görün:

```bash
tail -n 5 /tmp/novashop-traffic.log
```

### 5. PromQL ile RED ve USE sorguları

Prometheus adresini açınca **Query** sayfası gelir. Sorguyu en üstteki kutuya (1) yapıştırıp **Execute**'a (2) basın. Değerler **Table** sekmesinde, zaman grafiği **Graph** sekmesinde (3) görünür:

![Prometheus sorgusu](images/42-prometheus-query.png)

Spring servisleri (ui, cart, orders) ve catalog farklı metrik adları kullanır; checkout HTTP metriği üretmez.

Spring servislerinin saniyedeki istek sayısı (Rate):

```promql
sum by (job) (rate(http_server_requests_seconds_count[1m]))
```

Catalog'un saniyedeki istek sayısı:

```promql
sum by (job) (rate(gin_requests_total[1m]))
```

Spring servislerinde 5xx hata yüzdesi (Errors); hata yoksa `0` döner:

```promql
sum(rate(http_server_requests_seconds_count{status=~"5.."}[1m])) / sum(rate(http_server_requests_seconds_count[1m])) * 100
```

Catalog'da 5xx hata yüzdesi. Catalog hiç 5xx üretmediyse sonuç boş döner; bu normaldir:

```promql
sum(rate(gin_requests_total{code=~"5.."}[1m])) / sum(rate(gin_requests_total[1m])) * 100
```

Spring servislerinde p95 gecikme (Duration, saniye):

```promql
histogram_quantile(0.95, sum by (job, le) (rate(http_server_requests_seconds_bucket[1m])))
```

Catalog histogram üretmez, bu yüzden p95 hesaplanamaz; ortalama gecikme (saniye):

```promql
sum(rate(gin_request_duration_seconds_sum[1m])) / sum(rate(gin_request_duration_seconds_count[1m]))
```

Host CPU kullanımı yüzdesi (USE - Utilization):

```promql
100 - (avg by (instance) (rate(node_cpu_seconds_total{mode="idle"}[2m])) * 100)
```

Host'ta kullanılabilir bellek yüzdesi:

```promql
node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes * 100
```

### 6. Grafana: hazır panolar, manuel pano ve alarm

Grafana adresini yazdırın:

```bash
echo "https://$(hostname -s)-grafana.devopsatolyesi.com"
```

Alan adı açılmazsa IP adresiyle açın:

```bash
echo "http://$(curl -s ifconfig.me):13000"
```

Kullanıcı adı `admin`; parolayı `.env` dosyasından okuyun:

```bash
grep '^GRAFANA_ADMIN_PASSWORD=' .env | cut -d= -f2
```

Giriş ekranında **Email or username** alanına `admin` (1), **Password** alanına parolayı (2) yazıp **Log in** (3) deyin:

![Grafana girişi](images/00-grafana-giris.png)

#### 6.1 Hazır panolar

Panolar provisioning ile otomatik yüklenir, içe aktarma gerekmez. Sol menüden **Dashboards**'a tıklayın:

- **NovaShop** klasörü (1): `NovaShop — Microservices RED & Business Overview`, `NovaShop — Docker Containers & Host Overview`, `JVM (Micrometer)`
- **NovaShop Alerts** klasörü (2): `NovaShop — Alerting & Health Center`

![Hazır panolar](images/00b-hazir-panolar.png)

#### 6.2 grafana.com'dan ID ile pano içe aktarma

grafana.com'da topluluğun paylaştığı binlerce hazır pano vardır; her birinin bir ID'si olur. ID'yi yazınca Grafana panoyu indirir, siz yalnız veri kaynağını seçersiniz. Aşağıdaki panolar bu labın metrikleriyle veri gösterir:

| ID | Pano | Gösterdiği |
|---|---|---|
| `1860` | Node Exporter Full | Sunucunun CPU, bellek, disk ve ağ kullanımı (node-exporter) |
| `12900` | SpringBoot APM Dashboard | Spring servislerinin JVM heap, GC, CPU ve HTTP istekleri |
| `19004` | Spring Boot 3.x Statistics | Spring servisleri için JVM, HikariCP ve HTTP istatistikleri |

1. **Dashboards** sayfasında **New** (1), ardından **Import dashboard** (2) deyin.

   ![Import dashboard](images/19-new-import.png)

2. **Grafana.com dashboard URL or ID** kutusuna ID'yi, ör. `12900`, yazın (1) ve **Load**'a (2) basın.

   ![Pano ID](images/20-import-id.png)

3. **DS_PROMETHEUS** kutusunda **Prometheus**'u seçip (3) **Import**'a (4) basın. `1860` için bu kutu çıkmaz; doğrudan **Import**'a basın.

   ![Import seçenekleri](images/21-import-options.png)

4. Pano açılır. Üstteki açılır menülerle (Instance, Application gibi) servis seçebilirsiniz.

   ![SpringBoot APM Dashboard](images/22-springboot-apm.png)

   ![Node Exporter Full](images/23-node-exporter-full.png)

Topluluk panoları belirli etiket adlarına göre yazılır. Bir panelde `No data` görünüyorsa pano, bu labın metriklerinde olmayan bir etiket bekliyordur.

#### 6.3 Sıfırdan pano oluşturma

**Panel 1: istek hızı (Time series)**

1. **Dashboards** sayfasında **New** (1), ardından **New dashboard** (2) deyin.

   ![Yeni pano](images/01-yeni-pano.png)

2. Sağdaki panel kutusuna, **Drag or click to add a panel** (1), tıklayın.

   ![Panel ekleme](images/02-panel-ekle.png)

3. Eklenen paneldeki **Configure visualization**'a (1) tıklayın. Panel düzenleme ekranı açılır; veri kaynağı olarak **Prometheus** seçili gelir.

   ![Configure visualization](images/03-configure.png)

4. Sorgu satırında **Code**'u (1) seçin, sorguyu kutuya (2) yapıştırın ve **Run queries**'e (3) basın:

   ```promql
   sum by (job) (rate(http_server_requests_seconds_count[1m]))
   ```

   ![Sorgu](images/04-panel1-sorgu.png)

5. Sağ panelde **All visualizations** sekmesine (1) geçip **Time series**'i (2) seçin.

   ![Panel türü](images/05-panel1-tur.png)

6. **Title** alanına `Mikroservis İstek Hızları (RPS)` yazın (1) ve **Back**'e (2) basın. Çizgiler `novashop-cart`, `novashop-orders` gibi servis adlarıyla etiketlenir.

   ![Başlık](images/06-panel1-baslik.png)

**Panel 2: başarılı istek sayısı (Stat)**

7. Sağ kenardaki **+** simgesine (1), ardından panel kutusuna (2) tıklayın.

   ![İkinci panel](images/07-ikinci-panel.png)

8. **Configure visualization**'a tıklayın, **Code** moduna geçip sorguyu yapıştırın ve **Run queries**'e basın:

   ```promql
   sum(http_server_requests_seconds_count{status=~"2.."})
   ```

9. **All visualizations** (1) içinden **Stat**'ı (2) seçin. **Title** `Toplam Başarılı İstek (2xx)`, sonra **Back**. Varsayılan `80` eşiği yüzünden sayı kırmızı görünür; bu bir hata değildir.

   ![Stat seçimi](images/08-panel2-stat.png)

**Panel 3: CPU kullanımı (Gauge)**

10. Sağ kenardaki **+** ile yeni panel açın, **Configure visualization**'a tıklayın, **Code** moduna geçip sorguyu yapıştırın ve **Run queries**'e basın:

    ```promql
    100 - (avg(rate(node_cpu_seconds_total{mode="idle"}[2m])) * 100)
    ```

11. **All visualizations** (1) içinden **Gauge**'u (2) seçin ve **Title** alanına `Sunucu CPU Tüketimi` yazın.

    ![Gauge seçimi](images/09-panel3-gauge.png)

12. Değerin `%` ile gösterilmesi için birimi ayarlayın. Sağ panelin üstündeki büyüteç simgesine (1) tıklayın, **Search options** kutusuna `Unit` yazın (2) ve **Choose** menüsüne (3) tıklayın.

    ![Unit arama](images/10-panel3-unit.png)

13. Listede **Misc**'in (1) üzerine gelin ve sağda açılan listeden **Percent (0-100)**'ü (2) seçin.

    ![Percent seçimi](images/11-panel3-percent.png)

14. **Search options** kutusuna `Thresholds` yazın. `80` eşiğinin kırmızı rengine tıklayıp (1) sarıyı (2) seçin.

    ![Eşik rengi](images/12-panel3-renk.png)

15. **+ Add threshold**'a (3) basın; `90` eşiği eklenir. Rengine (4) tıklayıp kırmızı yapın, sonra **Back**.

    ![Eşikler](images/13-panel3-esikler.png)

**Panoyu kaydetme**

16. Sağ üstte **Save**'e (1) basın.

    ![Save](images/14-kaydet.png)

17. **Title** alanına `NovaShop Canlı İzleme` yazın (2) ve **Save**'e (3) basın.

    ![Kaydetme](images/15-kaydet-pencere.png)

<details>
<summary><strong>Pano <code>New dashboard</code> adıyla kaydedildiyse adını değiştirme</strong></summary>

1. Panoyu açın ve **Edit**'e (1) basın.

   ![Edit](images/16-pano-duzenle.png)

2. Sağ kenardaki dişli simgesine (1) tıklayın.

   ![Pano seçenekleri](images/16b-pano-disli.png)

3. **Title** alanına `NovaShop Canlı İzleme` yazın (2) ve **Save**'e (3) basın. Açılan pencerede yine **Save** deyin, sonra **Exit edit** ile çıkın.

   ![Title değiştirme](images/17-pano-adi.png)

</details>

#### 6.4 Alarm kuralı

Spring servislerinde 5xx oranı %5'i geçerse alarm verir. Grafana kuralı her dakika çalıştırır: sorgu oranı hesaplar, sonuç `5` eşiğiyle karşılaştırılır.

1. Sol menüden **Alerting > Alert rules**'u açın ve **+ New alert rule**'a (1) tıklayın.

   ![New alert rule](images/25-new-alert-rule.png)

2. **Name** alanına `NovaShopHighErrorRateAlert` yazın (1). **Define query and alert condition** bölümünde **Code** seçiliyken sorguyu kutuya (2) yapıştırın:

   ```promql
   sum(rate(http_server_requests_seconds_count{status=~"5.."}[1m])) / sum(rate(http_server_requests_seconds_count[1m])) * 100
   ```

   ![Ad ve sorgu](images/26-alert-name-query.png)

3. **Alert condition** kısmında **IS ABOVE** değerine `5` yazın (3) ve **Preview alert rule condition**'a (4) basın. Hata yokken sonuç `Normal` görünür.

   ![Eşik](images/27-alert-threshold.png)

4. **Add folder and labels** bölümünde **+ New folder**'a (5) tıklayın.

   ![New folder](images/28-alert-yeni-klasor.png)

5. **Folder name** alanına `NovaShop Manual Alerts` yazın (6) ve **Create**'e (7) basın.

   ![Klasör adı](images/29-alert-klasor-adi.png)

6. **Set evaluation behavior** bölümünde **+ New evaluation group**'a (8) tıklayın.

   ![New evaluation group](images/30-alert-yeni-grup.png)

7. Ad olarak `ecommerce-errors` (9), aralık olarak `1m` (10) yazıp **Create**'e (11) basın.

   ![Evaluation group](images/31-alert-grup-penceresi.png)

8. **Pending period** için **5m**'i (12) seçin. Varsayılan değer `1m`'dir.

   ![Pending period](images/32-alert-pending.png)

9. **Configure notifications** bölümünde **Contact point** olarak `empty`'yi seçin (13); bu lab'da bildirim gönderilmez. Ardından **Save**'e (14) basın.

   ![Kaydetme](images/33-alert-kaydet.png)

10. **Alert rules** listesinde `NovaShop Manual Alerts` altındaki `ecommerce-errors` adına tıklayın. Kural görünür; 5xx oranı %5'in altındayken durumu `Normal`'dir.

    ![Kural listede](images/34-alert-list.png)

### 7. SLO ve hata bütçesi

SLO %99.9 ise hata bütçesi %0.1'dir: 1000 isteğin en çok 1'i 5xx olabilir.

1. 6.3'teki panoyu açıp **Edit**'e basın, sağ kenardaki **+** simgesine, ardından panel kutusuna tıklayıp **Configure visualization**'a tıklayın. **Code** moduna geçip sorguyu yapıştırın; sorgu Spring servislerinde 5xx olmayan isteklerin oranını verir:

   ```promql
   sum(rate(http_server_requests_seconds_count{status!~"5.."}[30d])) / sum(rate(http_server_requests_seconds_count[30d])) * 100
   ```

2. **Run queries**'e basın, panel türünü **Gauge** yapın ve **Title** alanına `SLO - Başarı Oranı` yazın.
3. Birimi ayarlayın. Birim seçilmezse kadranda `%` işareti olmayan bir sayı görünür.

   a. Büyüteç simgesine tıklayıp **Search options** kutusuna `Unit` yazın (1) ve **Choose** menüsüne (2) tıklayın.

   ![Unit: arama](images/35-unit-1-search.png)

   b. **Misc**'in (3) üzerine gelin; sağda yeni bir liste açılır.

   ![Unit: Misc](images/36-unit-2-misc.png)

   c. Listeden **Percent (0-100)**'ü seçin (4). `Percent (0.0-1.0)` 0-1 arası değerler içindir, onu seçmeyin.

   ![Unit: Percent](images/37-unit-3-percent.png)

   d. **Unit** alanında `Percent (0-100)` yazar (5) ve kadrandaki değer `%` ile gösterilir.

   ![Unit: sonuç](images/38-unit-4-result.png)

4. **Search options** kutusuna `Min` yazın (1) ve **Min** alanına `98` girin (2). Kadran 98-100 aralığını gösterir; böylece %99 ile %99.9 arasındaki fark görünür olur.

   ![Min](images/39-slo-min.png)

5. **Search options** kutusuna `Max` yazın (3) ve **Max** alanına `100` girin (4).

   ![Max](images/40-slo-max.png)

6. **Search options** kutusuna `Thresholds` yazın (5). `80` değerini `99` yapın, **+ Add threshold**'a (6) basıp yeni satıra `99.9` yazın. Renkleri `99.9` için yeşil (7), `99` için sarı (8), **Base** için kırmızı (9) yapın.

   ![Thresholds](images/41-slo-thresholds.png)

7. **Back**'e basın, ardından **Save** ile panoyu kaydedin ve **Exit edit** ile düzenlemeden çıkın. Hiç 5xx üretmediyseniz kadran %100 ve yeşildir.

UI'nın `/utility/status/500` endpoint'i her çağrıda gerçek HTTP 500 döner. 200 adet 500 hatası üreterek hata bütçesini tüketin:

```bash
for i in $(seq 1 200); do curl -s -o /dev/null http://localhost:30080/utility/status/500; done
```

Hataların Prometheus'a ulaştığını kontrol edin (0'dan büyük bir sayı döner):

```bash
curl -s 'http://localhost:19090/api/v1/query' --data-urlencode 'query=sum(http_server_requests_seconds_count{job="novashop-ui",status="500"})' | jq -r '.data.result[0].value[1]'
```

Bir dakika içinde `SLO - Başarı Oranı` kadranı %99.9'un altına düşer: hata bütçesi tükenmiştir. Değer %99 ile %99.9 arasındaysa sarı, %99'un altındaysa kırmızı görünür.

![SLO sonra](images/28-slo-after.png)

6.4'teki alarm bu sırada yalnız `Pending` olur ve sonra `Normal`'e döner. **Pending period** `5m` olduğu için koşul 5 dakika kesintisiz sürmeden alarm `Firing` olmaz. Kısa bir hata patlaması alarm üretmez; gerçek ortamda da istenen budur.

`Firing` durumunu görmek için 6.5 dakika boyunca saniyede en çok 5 hata üretin; komut bitince kendiliğinden durur:

```bash
end=$((SECONDS+390)); while [ $SECONDS -lt $end ]; do curl -s -o /dev/null http://localhost:30080/utility/status/500; sleep 0.2; done
```

Komut çalışırken `ecommerce-errors` sayfasını ara ara yenileyin. Kuralın solundaki işaret önce sarı halka (`Pending`), 5-6 dakika sonra kırmızı ünlem (`Firing`) olur:

![Alarm Firing](images/29-slo-alert-firing.png)

### 8. Dağıtık izler (OTel Collector ve Jaeger)

`UI -> Cart -> Checkout -> veritabanı` zincirini taklit eden örnek izleri OTel Collector'a (4466) gönderin:

```bash
python3 scripts/generate-sample-traces.py
```

Jaeger UI yalnızca sunucu içinde (`127.0.0.1:16686`) açıktır. Kendi bilgisayarınızın terminalinde arka planda çalışan bir SSH tüneli açın (`<KULLANICI>` ve `<SUNUCU>` yerine kendi bilgilerinizi yazın):

```bash
ssh -f -N -L 16686:127.0.0.1:16686 <KULLANICI>@<SUNUCU>
```

- `-L 16686:127.0.0.1:16686`: bilgisayarınızın 16686 portuna gelen bağlantıyı sunucunun içindeki Jaeger'a taşır.
- `-N`: sunucuda komut çalıştırmaz, yalnız tüneli tutar.
- `-f`: tüneli arka plana alır; komut terminali hemen geri verir.

İşiniz bitince tüneli kapatın:

```bash
pkill -f "16686:127.0.0.1:16686"
```

1. Tarayıcıda http://localhost:16686 adresini açın. **Service** menüsünden `novashop-ui`'yi seçin (1) ve **Find Traces**'e (2) tıklayın.

   ![Jaeger arama](images/30-jaeger-search.png)

2. Sağda son izler listelenir. Üstteki grafikte her nokta bir izdir; yukarıdakiler yavaş, kırmızılar hatalı isteklerdir. **Errors** sütununa tıklayıp hatalı izleri üste alın ve bir izin adına (3) tıklayın.

   ![İz listesi](images/31-jaeger-results.png)

3. İz, şelale (waterfall) görünümünde açılır (4). Her satır bir servistir; çubuğun uzunluğu o serviste harcanan süreyi gösterir. Örnekte `POST /order/submit` isteği 338 ms sürmüş; bunun 116 ms'si `novashop-checkout`'ta geçmiş, o sürenin 67 ms'si veritabanı yazmasıdır. Süreler her çalıştırmada değişir.

   ![İz ayrıntısı](images/32-jaeger-trace.png)

### 9. Otomatik doğrulama

UI'nın sağlığını ve metriklerini, ayrıca Prometheus'un ayakta olduğunu kontrol eden betiği çalıştırın:

```bash
bash scripts/verify/verify-lab-10.sh 30080 localhost
```

*Beklenen:* son satırda `=== [LAB-10] Gözlemlenebilirlik Doğrulama Tamamlandı ===`.

## Temizlik

Trafik simülatörünü durdurun:

```bash
pkill -f simulate-traffic.py
```

Gözlemlenebilirlik container'larını ve volume'larını silin. Oluşturduğunuz panolar ve alarm kuralı da Grafana container'ı ile birlikte silinir:

```bash
bash scripts/compose-observability.sh down -v
```

Bu lab için çekilen image'ları silin:

```bash
docker image rm grafana/grafana:13.4.1 prom/prometheus:v3.17.0 prom/alertmanager:v0.35.1 prom/node-exporter:v1.13.1 ghcr.io/google/cadvisor:v0.61.1 otel/opentelemetry-collector-contrib:0.167.0 jaegertracing/jaeger:2.20.0
```

Simülatörün log dosyasını silin:

```bash
rm -f /tmp/novashop-traffic.log
```

LAB-10 Kind cluster'ını silin (başka cluster'lara dokunmaz):

```bash
kind delete cluster --name novashop-cluster
```

Kind worker'larının host'a yazdığı pod log dizinini silin:

```bash
sudo rm -rf /var/log/novashop-kind
```

Ön Koşullar'da `k8s-labs`'ı durdurmadıysanız temizlik burada biter; aşağıdaki adımlar yalnız durdurduysanız gerekir.

`k8s-labs`'ı geri başlatın; önce control-plane, sonra worker'lar:

```bash
docker start k8s-labs-control-plane && docker start k8s-labs-worker k8s-labs-worker2
```

`kubectl`'i yeniden `k8s-labs` cluster'ına yönlendirin (LAB-10 varsayılan context'i değiştirmişti):

```bash
kubectl config use-context kind-k8s-labs
```

API server'ın açılmasını bekleyip node'ların `Ready` olduğunu doğrulayın (yeniden başlatma sonrası API server birkaç saniye `Forbidden` döner):

```bash
until kubectl get nodes >/dev/null 2>&1; do sleep 3; done
```

```bash
kubectl wait --for=condition=Ready nodes --all --timeout=180s
```

Yeniden başlatma sonrası bazı pod'lar API server açılana kadar birkaç kez yeniden başlar ve 1-2 dakikada kendiliğinden düzelir. Bir dakika bekleyip `Running`/`Completed` olmayan pod'ları listeleyin:

```bash
sleep 60; kubectl get pods -A --no-headers | grep -vE 'Running|Completed' || echo "Tüm pod'lar çalışıyor"
```

Listede hâlâ pod varsa ait olduğu deployment'ı yeniden başlatın (`<NAMESPACE>` ve `<DEPLOYMENT>` listedeki pod'un namespace'i ve adının son iki parçası çıkarılmış hali):

```bash
kubectl rollout restart deployment -n <NAMESPACE> <DEPLOYMENT>
```
