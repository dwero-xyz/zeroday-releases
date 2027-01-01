# ZeroDay: install files

ZeroDay is a self-hosted vulnerability management platform. It is commercial software; see `LICENSE`.

ZeroDay checks its license online once a day, so the server needs outbound HTTPS to `trial.dwero.xyz`.

Images and binaries: Linux x86_64 and arm64. Clone this repository, then pick one method.

```sh
git clone https://github.com/dwero-xyz/zeroday-releases.git && cd zeroday-releases
```

## Docker Compose

```sh
(umask 077; printf 'ZERODAY_DB_PASSWORD=%s\nZERODAY_APP_KEY=%s\n' "$(openssl rand -hex 24)" "$(openssl rand -base64 32)" > .env)
docker compose up -d
```

Keep `.env` safe and backed up: without `ZERODAY_APP_KEY`, stored integration secrets cannot be read.

Create the first admin user (you are asked for a password of at least 12 characters):

```sh
read -rs -p 'Password: ' PW && printf '%s\n' "$PW" | docker compose exec -T zeroday \
  /usr/local/bin/zeroday admin create-user --email you@example.com --name "Your Name"
```

Open <http://localhost:8080> and sign in. A new install is locked until you choose **Start 15-day trial**
or paste a license key. Starting a trial sends your organisation name, admin email and installation details
to Dwero; your findings, reports and assets are never sent.

For HTTPS through Caddy: set `ZERODAY_HOSTNAME` in `.env`, then `docker compose --profile tls up -d`.

Session cookies require HTTPS or `localhost`. For plain HTTP on a trusted LAN only, set
`ZERODAY_COOKIE_SECURE=false` in `.env`; passwords then travel unencrypted. Behind a proxy, set
`ZERODAY_TRUSTED_PROXIES` to the proxy's address or range.

## Kubernetes (Helm)

The chart expects your own PostgreSQL and S3 storage. See `deploy/helm/zeroday/values.yaml`.

```sh
helm install zeroday deploy/helm/zeroday \
  --set-string secrets.ZERODAY_DATABASE_URL='postgres://USER:PASSWORD@HOST:5432/zeroday' \
  --set config.ZERODAY_STORAGE_S3_BUCKET=YOUR_BUCKET
```

## Linux service (systemd)

Install the binary with `install.sh`, then follow the steps at the top of `deploy/systemd/zeroday.service`.

```sh
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/dwero-xyz/zeroday-releases/main/install.sh | sh
```

## SAML sign-in (optional, Docker Compose)

A bundled Keycloak connects your SAML identity provider to ZeroDay. Do the Docker Compose steps first.
You need a host name for the broker and a TLS certificate for it.

```sh
mkdir -p deploy/saml/generated/tls    # put tls.crt and tls.key here; the key must be readable by uid 101
deploy/saml/setup.sh --broker-url https://sso.example.com:8443 --zeroday-url https://zeroday.example.com
deploy/saml/create-db.sh
docker compose --env-file .env --env-file deploy/saml/generated/saml.env \
  -f docker-compose.yml -f docker-compose.saml.yml up -d
deploy/saml/apply-client-secret.sh
deploy/saml/add-idp.sh idp-metadata.xml
```

Your identity provider must send a `groups` attribute with `zd-admins`, `zd-writers` or `zd-readers`.

## Help

Licenses and sales: business@dwero.xyz. Security reports: tech@dwero.xyz.
