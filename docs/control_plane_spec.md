# Hex Tunnel — Спецификация Control Plane (Self-Hosted Ingress)

Этот документ описывает контракт между мобильным клиентом **Hex Tunnel** и вашим
собственным сервером (или кластером серверов) Control Plane для режима
`Allowlisted Ingress` (подписанные бандлы ingress-конфигураций с ротацией ключей
и отказоустойчивым failover).

---

## 1. Настройка клиента при сборке

Конфигурация Control Plane задаётся на этапе сборки через `--dart-define` (или
через GitHub Actions Repository Variables в `.github/workflows/release.yml`):

| Переменная | Формат | Описание |
|---|---|---|
| `HEX_DEBLOCKER_CONTROL_URLS` | `https://cp1.example.com/bundle.json,https://cp2.example.com/bundle.json` | Список HTTPS-эндпоинтов (через запятую или `;`). Клиент опрашивает их по очереди с автоматическим failover. |
| `HEX_DEBLOCKER_PUBKEYS` | `k1:<base64_32B>,k2:<base64_32B>` | Запиненные публичные ключи **Ed25519** (32 байта в Base64). Поддерживается несколько ключей для бесшовной ротации. |

> **Fail-closed:** как только в сборке задан `HEX_DEBLOCKER_PUBKEYS`, клиент
> принимает **только** бандлы с валидной асимметричной подписью `ed25519:...`.
> Неподписанные бандлы и `sha256:`-заглушки автоматически отклоняются.

Пример локальной релизной сборки:

```bash
flutter build apk --release --split-per-abi --obfuscate --split-debug-info=build/debug_info \
  --dart-define=HEX_DEBLOCKER_CONTROL_URLS=https://cp1.example.com/v1/bundle.json,https://cp2.example.com/v1/bundle.json \
  --dart-define=HEX_DEBLOCKER_PUBKEYS=k1:BASE64_PUBLIC_KEY_1,k2:BASE64_PUBLIC_KEY_2
```

---

## 2. HTTP-требования к серверу

- **Только HTTPS** (редиректы `https -> http` и адреса loopback блокируются клиентом).
- Метод: `GET`, заголовок ответа `Content-Type: application/json`.
- Максимальный размер тела: **256 КБ** (приложение читает ответ потоково с лимитом).
- Рекомендуется раздавать статический подписанный JSON через CDN/Nginx/Caddy с
  коротким `Cache-Control` (5–15 минут), а подписывать бандл офлайн или на
  изолированном CI-сервере — приватный ключ Ed25519 не должен лежать на edge-сервере.

---

## 3. Формат JSON-бандла

```json
{
  "rolloutFlags": {
    "enabled": true
  },
  "deliveryMode": "allowlisted_ingress",
  "bundleVersion": 2,
  "createdAt": "2026-12-14T12:00:00Z",
  "ttlSeconds": 604800,
  "diagnosticPolicy": "prod_ingress_v1",
  "ingressConfig": {
    "enabled": true,
    "provider": "hex-edge-eu1",
    "outboundType": "vless",
    "edgeHost": "edge1.example.com",
    "edgePort": 443,
    "transport": "ws",
    "path": "/ws/hex",
    "hostHeader": "cdn.example.com",
    "sni": "cdn.example.com",
    "alpn": ["h2", "http/1.1"],
    "grpcServiceName": "",
    "username": "",
    "password": "",
    "uuid": "11111111-1111-1111-1111-111111111111",
    "skipCertVerify": false,
    "fingerprint": "chrome",
    "realityEnabled": false,
    "realityPublicKey": "",
    "realityShortId": "",
    "echEnabled": false,
    "allowDirectFallback": true,
    "originHint": "remote_control_plane",
    "policyTag": "prod_v1",
    "configVersion": 1,
    "expiresAt": null
  },
  "ingressEndpoints": [
    {
      "enabled": true,
      "provider": "hex-edge-eu2",
      "outboundType": "trojan",
      "edgeHost": "edge2.example.com",
      "edgePort": 443,
      "transport": "grpc",
      "path": "",
      "hostHeader": "edge2.example.com",
      "sni": "edge2.example.com",
      "alpn": ["h2"],
      "grpcServiceName": "hex-grpc",
      "password": "STRONG_SECRET_PASSWORD",
      "fingerprint": "chrome"
    }
  ],
  "trafficPolicy": {
    "directDomainSuffixes": [".ru", ".рф", ".su", ".moscow", ".tatar"],
    "directExactDomains": ["gosuslugi.ru"],
    "ingressDomainSuffixes": [],
    "ingressExactDomains": [],
    "fallbackToIngressForUnknownHttps": true,
    "allowDirectForPrivateIp": true,
    "blockUnsupportedUdp": true,
    "blockIpv6WhenNeeded": false,
    "policyVersion": 1
  },
  "checksum": "<hex_sha256_of_canonical_integrity_json>",
  "signature": "ed25519:k1:<base64_64byte_signature>"
}
```

### Поля, покрываемые подписью (`toIntegrityJson`)

Клиент вычисляет канонический JSON (рекурсивная сортировка ключей объектов по
возрастанию, без пробелов, UTF-8) **строго по следующим 7 полям**:

```json
{
  "bundleVersion": 2,
  "createdAt": "2026-12-14T12:00:00Z",
  "deliveryMode": "allowlisted_ingress",
  "diagnosticPolicy": "prod_ingress_v1",
  "ingressConfig": { "...все 25 полей DeblockerIngressConfig..." },
  "trafficPolicy": { "...все 9 полей DeblockerTrafficPolicy..." },
  "ttlSeconds": 604800
}
```

- `checksum` = `sha256(canonical_utf8_bytes).hexdigest()`
- `signature` = `ed25519:<keyId>:<base64(ed25519_sign(private_key, canonical_utf8_bytes))>`

---

## 4. Пример генерации ключей и подписи бандла (Python)

```python
import base64, hashlib, json
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

# 1. Генерация пары ключей (один раз, приватный ключ хранить в секрете!)
priv = Ed25519PrivateKey.generate()
pub_b64 = base64.b64encode(
    priv.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
).decode("ascii")
print("HEX_DEBLOCKER_PUBKEYS=k1:" + pub_b64)

# 2. Канонизация и подпись integrity-части бандла
integrity_obj = {
    "deliveryMode": bundle["deliveryMode"],
    "ingressConfig": bundle["ingressConfig"],
    "trafficPolicy": bundle["trafficPolicy"],
    "diagnosticPolicy": bundle["diagnosticPolicy"],
    "createdAt": bundle["createdAt"],
    "ttlSeconds": bundle["ttlSeconds"],
    "bundleVersion": bundle["bundleVersion"],
}
canonical = json.dumps(
    integrity_obj,
    sort_keys=True,
    separators=(",", ":"),
    ensure_ascii=False,
).encode("utf-8")

bundle["checksum"] = hashlib.sha256(canonical).hexdigest()
sig = priv.sign(canonical)
bundle["signature"] = "ed25519:k1:" + base64.b64encode(sig).decode("ascii")
```

---

## 5. Безопасная ротация ключей и серверов

1. Сгенерируйте новую пару ключей `k2`.
2. Выпустите обновление клиента с `HEX_DEBLOCKER_PUBKEYS=k1:<old>,k2:<new>`.
3. Когда пользователи обновятся, переключите подпись бандла на `ed25519:k2:...`.
4. В следующем релизе уберите `k1` из `HEX_DEBLOCKER_PUBKEYS`.
5. Для добавления/замены серверов перечислите несколько URL в `HEX_DEBLOCKER_CONTROL_URLS`
   и/или несколько резервных узлов в `ingressEndpoints`.
