# LAB-11 — Merkezi Loglama: Elasticsearch, Kibana ve Fluent Bit

## Amaç

- Elasticsearch, Kibana ve Fluent Bit ile merkezi log altyapısını Docker Compose ile kurmak.
- NovaShop pod loglarını (Kind), Ubuntu sistem loglarını ve örnek uygulama/CI loglarını tek yerde toplamak.
- Kibana'da Data View, Discover (KQL ve `trace_id` korelasyonu), Lens panosu ve log tabanlı alarm kurmak.

## Ön Koşullar

- Docker ve Docker Compose v2, `curl`, `jq`, `python3`. Komutlar repo kökünden çalıştırılır (`cd ~/novashop`).
- ELK yaklaşık 2.5 GB RAM kullanır; ağır başka lab'ları kapatın.

Trafik ve log üreten Python betikleri `requests` modülünü kullanır; kurun:

```bash
sudo apt-get install -y python3-requests
```

**Port uyarısı:** Bu lab aşağıdaki host portlarını kullanır; başka bir lab veya container bu portları tutuyorsa ELK başlamaz.

| Port | Servis | Erişim |
|---|---|---|
| 9200 | Elasticsearch REST API | Sunucu içinden (`curl http://localhost:9200`) |
| 15601 | Kibana | Tarayıcı (alan adı yuvası) |
| 24224 | Fluent Bit forward (TCP/UDP) | Sunucu içinden; Docker fluentd logging driver |

Portların boş olduğunu kontrol edin; doluysa portu tutan süreç görünür, boşsa `Portlar boş` yazar:

```bash
ss -ltnp | grep -E ':(9200|15601|24224) ' || echo "Portlar boş"
```

Doluysa portu tutan container'ı bulun ve o lab'ı kapatın (ör. başka bir ELK lab'ı):

```bash
docker ps --format '{{.Names}}\t{{.Ports}}' | grep -E ':(9200|15601|24224)->' || echo "Portları tutan container yok"
```

Pod loglarının toplanması için NovaShop servisleri `novashop-cluster` Kind cluster'ında çalışıyor olmalıdır. Bu cluster'ın config dosyası her worker'ın pod log dizinini host'ta ayrı bir klasöre (`/var/log/novashop-kind/worker1`, `worker2`) bağlar; Fluent Bit logları buradan okur. Cluster yoksa kurun (LAB-10'daki kurulumla aynıdır):

```bash
bash scripts/setup-kind-cluster.sh
```

Pod'ların `Running` olduğunu kontrol edin:

```bash
kubectl get pods -n novashop
```

## Mimari

```mermaid
flowchart LR
    subgraph Host["Sunucu"]
        Pods["Kind novashop pod logları<br/>/var/log/novashop-kind/*/novashop_*"]
        Sys["Ubuntu<br/>/var/log/syslog, /var/log/auth.log"]
        Drv["Docker container'ları<br/>fluentd logging driver :24224"]
        Sim["scripts/simulate-traffic.py<br/>örnek uygulama ve Jenkins logları"]
    end
    Pods --> FB["Fluent Bit"]
    Sys --> FB
    Drv --> FB
    FB --> ES[("Elasticsearch :9200<br/>novashop-k8s-*<br/>novashop-ubuntu-*<br/>novashop-docker-*")]
    Sim -->|_bulk API| ES2[("novashop-docker-*<br/>novashop-k8s-*<br/>novashop-jenkins-*<br/>novashop-ubuntu-*")]
    ES --- ES2
    ES --> KB["Kibana :15601<br/>Discover, Lens, Alerting"]
```

| Kaynak | Nasıl toplanır | İndeks |
|---|---|---|
| NovaShop pod logları | Fluent Bit `tail`: `/var/log/novashop-kind/*/novashop_*/*/*.log` (yalnızca `novashop` namespace'i) | `novashop-k8s-*` |
| Ubuntu sistem logları | Fluent Bit `tail`: `/var/log/syslog`, `/var/log/auth.log` | `novashop-ubuntu-*` |
| Docker container logları | Fluent Bit `forward` (:24224); yalnızca fluentd logging driver ile log gönderen container'lar | `novashop-docker-*` |
| Jenkins CI/CD logları | **Simülasyon:** `scripts/simulate-traffic.py` örnek pipeline logu yazar; gerçek Jenkins container'ı okunmaz | `novashop-jenkins-*` |

Fluent Bit sunucudaki tüm container'ların log dosyalarını okumaz; aksi halde ilgisiz loglar indekslenir ve Elasticsearch'in 512 MB heap'i dolar.

## Adım Adım Uygulama Rehberi

### 1. ELK yığınını başlatma

Elasticsearch, Kibana ve Fluent Bit'i başlatın:

```bash
docker compose -p novashop-logging -f deploy/logging/docker-compose.logging.yml up -d
```

Elasticsearch istek kabul edene kadar bekleyin (komut hazır olunca döner):

```bash
until curl -fsS http://localhost:9200/_cluster/health >/dev/null; do sleep 2; done
```

Tüm `novashop-*` indeksleri için tek shard / sıfır replica kullanan index template'i ve bugünün indekslerini oluşturun. Tek node'lu ortamda indeksler böylece `green` olur ve `log` alanı çakışması yaşanmaz:

```bash
bash scripts/setup-elasticsearch-indices.sh
```

Container'ları listeleyin:

```bash
docker compose -p novashop-logging -f deploy/logging/docker-compose.logging.yml ps
```

*Beklenen:* `novashop-elasticsearch`, `novashop-kibana`, `novashop-fluent-bit` çalışır durumda.

Küme sağlığını sorgulayın:

```bash
curl -s http://localhost:9200/_cluster/health | jq '{status, number_of_nodes}'
```

*Beklenen:* `"status": "green"` (veya `yellow`), `"number_of_nodes": 1`.

Kibana adresini yazdırın ve tarayıcıda açın; ilk açılış 1-2 dakika sürebilir:

```bash
echo "https://$(hostname)-kibana.devopsatolyesi.com"
```

### 2. Log üretme ve indeksleri kontrol etme

UI'ya istek gönderip Elasticsearch'e örnek uygulama, Kubernetes, Jenkins ve Ubuntu logları yazın. Her istek için 2 log olayı üretilir. İzler OTel adresine gönderilir; LAB-10 yığını kapalıysa çıktıda `0/N dağıtık iz` yazar, bu lab için sorun değildir:

```bash
python3 scripts/simulate-traffic.py --burst 40 --log-multiplier 2 --ui-url http://localhost:30080 --es-url http://localhost:9200 --otel-url http://localhost:4466/v1/traces
```

Fluent Bit'in mapping hatası almadığını kontrol edin:

```bash
docker logs --since 5m novashop-fluent-bit 2>&1 | grep -Ei 'mapping.*conflict|cannot.*merge' || echo "Mapping conflict yok."
```

Fluent Bit'in gerçek pod loglarını topladığını kontrol edin; simülatör kayıtlarında `trace_id` vardır, Fluent Bit'in okuduğu pod loglarında yoktur. Sayı 0'dan büyük olmalıdır:

```bash
sleep 10; curl -s 'http://localhost:9200/novashop-k8s-*/_count?q=NOT%20_exists_:trace_id' | jq .count
```

İndeksleri ve doküman sayılarını listeleyin:

```bash
curl -s 'http://localhost:9200/_cat/indices/novashop-*?v&h=health,index,docs.count&s=index'
```

*Beklenen:* bugünün tarihiyle `novashop-docker-*`, `novashop-jenkins-*`, `novashop-k8s-*`, `novashop-ubuntu-*` indeksleri `green` ve `docs.count` 0'dan büyük.

<details>
<summary><strong><code>can't merge a non object mapping [log]</code> hatası görülürse</strong></summary>

Aynı indekste `log` alanı hem metin hem nesne olarak yazılmıştır. Fluent Bit'i güncel yapılandırmayla yeniden başlatın:

```bash
docker compose -p novashop-logging -f deploy/logging/docker-compose.logging.yml restart fluent-bit
```

Yalnızca bugünün NovaShop indekslerini silip temiz şemayla yeniden oluşturun (geçmiş günlere dokunmaz):

```bash
bash scripts/setup-elasticsearch-indices.sh localhost:9200 --reset-today
```

</details>

### 3. Elasticsearch API: doküman ekleme, arama, mapping

`novashop-demo` indeksine bir hata kaydı ekleyin; indeks yoksa otomatik oluşur:

```bash
curl -s -X POST http://localhost:9200/novashop-demo/_doc -H "Content-Type: application/json" -d '{"@timestamp":"2026-01-01T12:00:00Z","service":"novashop-checkout","level":"ERROR","http_status":504,"trace_id":"c1d2e3f4a5b67890","message":"Payment gateway timeout after 5000ms"}' | jq '{_index, result}'
```

*Beklenen:* `"result": "created"`.

Eklenen kaydı arayın (ilk sorgudan önce indeks yenilemesi için 1 saniye bekler):

```bash
sleep 1; curl -s "http://localhost:9200/novashop-demo/_search?q=level:ERROR" | jq '.hits.hits[0]._source'
```

Elasticsearch'in alanlar için otomatik oluşturduğu şemayı (mapping) görün; metin alanları hem `text` (tam metin arama) hem `keyword` (tam eşleşme, filtre, gruplama) olarak indekslenir:

```bash
curl -s http://localhost:9200/novashop-demo/_mapping | jq '.["novashop-demo"].mappings.properties.service'
```

Aynı işlemler Kibana'da **Management > Dev Tools** konsolundan da yapılabilir:

```http
GET novashop-demo/_mapping
```

### 4. Kibana örnek veri seti

Kibana'nın hazır eCommerce örnek verisini ve panosunu yükleyin:

```bash
bash scripts/load-kibana-sample-data.sh
```

Arayüzden yüklemek için: Kibana ana sayfası > **Add sample data** > **Sample eCommerce orders** > **Add data**; ardından **View data** ile `[eCommerce] Revenue Dashboard` açılır.

### 5. Data View tanımlama

Discover ve panolarda indeksleri sorgulamak için Data View gerekir. `novashop-*`, `novashop-docker-*`, `novashop-k8s-*`, `novashop-jenkins-*`, `novashop-ubuntu-*` görünümlerini API ile oluşturun:

```bash
bash scripts/setup-kibana-dataviews.sh
```

Arayüzden oluşturmak için:

1. **Management > Stack Management > Kibana > Data Views**'a tıklayın.
2. **Create data view**: **Name** `NovaShop — Tüm Loglar`, **Index pattern** `novashop-*`, **Timestamp field** `@timestamp`.
3. **Save data view to Kibana**.

### 6. Discover ve KQL

**Analytics > Discover**'ı açın, sol üstten `novashop-*` görünümünü seçin, zaman aralığını **Last 1 hour** yapın. Arama çubuğuna yazılacak örnek KQL sorguları:

| Amaç | KQL |
|---|---|
| Yalnızca hatalar | `level: "ERROR"` |
| Tek servisin hataları | `service: "novashop-checkout" and level: "ERROR"` |
| HTTP 5xx | `http_status >= 500` |
| Kubernetes pod logları | `log_source: "kubernetes_pod"` |
| Ubuntu sistem logları | `log_source: "ubuntu_system"` |
| Jenkins (simülasyon) logları | `log_source: "jenkins_cicd"` |
| Jenkins (simülasyon) hataları | `log_source: "jenkins_cicd" and level: "ERROR"` |

#### 6.1 Trace-ID korelasyonu

Simülatörün ürettiği loglarda bir isteğin geçtiği tüm servisler aynı `trace_id`'yi taşır. En son üretilen `trace_id`'yi bulun:

```bash
curl -s 'http://localhost:9200/novashop-*/_search?size=1&sort=@timestamp:desc&q=_exists_:trace_id' | jq -r '.hits.hits[0]._source.trace_id'
```

Çıkan değeri Discover'da arayın (`<TRACE_ID>` yerine yapıştırın); aynı isteğe ait satırlar servis servis kronolojik sırayla listelenir:

```kql
trace_id: "<TRACE_ID>"
```

Aynı sorgu terminalden:

```bash
TRACE_ID=$(curl -s 'http://localhost:9200/novashop-*/_search?size=1&sort=@timestamp:desc&q=_exists_:trace_id' | jq -r '.hits.hits[0]._source.trace_id')
curl -s "http://localhost:9200/novashop-*/_search?size=20&sort=@timestamp:asc&q=trace_id:${TRACE_ID}" | jq -r '.hits.hits[]._source | "\(.["@timestamp"]) \(.service) \(.level) \(.message)"'
```

### 7. Kibana panoları

#### 7.1 Hazır panoyu içe aktarma

Merkezi loglama panosunu Saved Objects API ile yükleyin:

```bash
bash scripts/import-kibana-dashboard.sh
```

Panoyu canlı veriyle beslemek için daha fazla log üretin:

```bash
bash scripts/simulate-traffic.sh --burst 250 --log-multiplier 4 --ui-url http://localhost:30080
```

Pano adresini yazdırın:

```bash
echo "https://$(hostname)-kibana.devopsatolyesi.com/app/dashboards#/view/novashop-central-logging"
```

İndeks, kaynak, servis, seviye ve son hataları özetleyen Markdown raporu üretin (dosya yolu çıktıda yazar):

```bash
python3 scripts/generate-lab11-report.py
```

#### 7.2 Lens ile sıfırdan pano

1. **Analytics > Dashboards > Create dashboard > Create visualization**'a tıklayın; veri kaynağı `novashop-*`.
2. **Panel 1 (Metric):** sağdaki listeden **Records**'u ortaya sürükleyin. **Save and return**.
3. **Panel 2 (Donut):** `service.keyword` alanını ortaya sürükleyin, grafik tipi **Donut**. **Save and return**.
4. **Panel 3 (Hata trendi):** arama çubuğuna `level: "ERROR"`; yatay eksen `@timestamp`, dikey eksen **Records**, tip **Bar**. **Save and return**.
5. **Panel 4 (Jenkins aşamaları, simülasyon):** arama çubuğuna `log_source: "jenkins_cicd"`; yatay eksen `stage.keyword`, dikey eksen **Records**. **Save and return**.
6. Sağ üstte **Save**: `NovaShop — Canlı Operasyon Panosu`.

Log tabanlı başarı oranı (SLI) için yeni bir **Metric** panelinde **Formula** alanına yazın; hatasız log satırlarının yüzdesini verir:

```text
(count() - count(kql='level: "ERROR"')) / count() * 100
```

### 8. Log tabanlı alarm

Son 5 dakikada `level: "ERROR"` olan log sayısı 5'i geçerse alarm verir. KQL filtresi gerektiği için **Elasticsearch query** kural türü kullanılır (**Index threshold** türü KQL filtresi desteklemez).

1. **Management > Stack Management > Alerts and Insights > Rules > Create rule**.
2. **Rule type:** `Elasticsearch query`.
3. **Query type:** `KQL or Lucene`; **Data view:** `novashop-*`; **Query:** `level: "ERROR"`.
4. **WHEN** `count()` **IS ABOVE** `5` **FOR THE LAST** `5 minutes`.
5. **Name:** `Kritik Mikroservis Hata Alarmı`; **Check every** `1 minute`.
6. **Save**.

Hata yoğun log ve istek üreterek kuralı tetikleyin:

```bash
bash scripts/simulate-traffic.sh --error-burst --burst 25 --ui-url http://localhost:30080
```

1-2 dakika içinde **Rules** sayfasında kuralın durumu `Active` olur ve **Alerts** sekmesinde yeni uyarı görünür.

### 9. Otomatik doğrulama

Elasticsearch, indeksler ve yapılandırmayı kontrol eden betiği çalıştırın:

```bash
bash scripts/verify/verify-lab-11.sh localhost:9200
```

*Beklenen:* son satırda `=== [LAB-11] Merkezi Günlükleme Doğrulama Tamamlandı ===`.

## Temizlik

ELK container'larını ve Elasticsearch verisini (volume) silin:

```bash
docker compose -p novashop-logging -f deploy/logging/docker-compose.logging.yml down -v
```

Ön Koşullar'da kurulan `novashop-cluster` Kind cluster'ını silin (başka cluster'lara dokunmaz):

```bash
kind delete cluster --name novashop-cluster
```

Kind worker'larının host'a yazdığı pod log dizinini silin:

```bash
sudo rm -rf /var/log/novashop-kind
```

Sunucuda `k8s-labs` cluster'ı varsa `kubectl`'i yeniden ona yönlendirin (kurulum betiği varsayılan context'i değiştirmişti):

```bash
kind get clusters | grep -qx k8s-labs && kubectl config use-context kind-k8s-labs || echo "k8s-labs yok"
```
