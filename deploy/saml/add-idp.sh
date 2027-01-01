#!/usr/bin/env bash
# Adds the customer's SAML identity provider to the ZeroDay realm of the broker from its metadata.
# The IdP's signing certificate is pinned from the metadata, and signed assertions are required:
# an unsigned or wrongly signed assertion is refused by the broker.
#
#   deploy/saml/add-idp.sh --env-file deploy/saml/generated/saml.env /path/to/idp-metadata.xml
#
# Group mapping: for each group in ZERODAY_OIDC_ROLE_MAP (zeroday.env next to the env file), a
# Keycloak group mapper copies the SAML attribute value into the Keycloak group of the same name.
# ZeroDay then reads that group from the `groups` claim. So the IdP must send a group attribute whose
# values are the ZeroDay group names (zd-admins, zd-writers, zd-readers by default).
#
# Options:
#   --env-file FILE    the saml.env from setup.sh (default deploy/saml/generated/saml.env)
#   --container NAME   use podman on a running broker container instead of docker compose (lab/tests)
#   --groups-attr A    SAML attribute holding group names (default: groups)
#   --allow-http-idp   lab only: accept an http:// single sign-on address
#
# The metadata must hold exactly one signing certificate. Two or more is refused, because which one
# to trust is a decision for the admin. Run once per IdP: a second run with the same alias fails.
#
# Admin access runs inside the broker container with its own admin password; nothing is printed.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
ENV_FILE="$HERE/generated/saml.env"
CONTAINER=""
GROUPS_ATTR="groups"
ALLOW_HTTP_IDP=""
ALIAS="corp-saml"
DISPLAY_NAME="Corporate SAML"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --env-file) ENV_FILE="${2:?}"; shift 2 ;;
    --container) CONTAINER="${2:?}"; shift 2 ;;
    --groups-attr) GROUPS_ATTR="${2:?}"; shift 2 ;;
    --allow-http-idp) ALLOW_HTTP_IDP="--allow-http-idp"; shift ;;
    *) break ;;
  esac
done
META="${1:?usage: add-idp.sh [--env-file FILE] [--container NAME] <idp-metadata.xml>}"
[[ -r "$ENV_FILE" && -r "$META" ]] || { echo "error: env file or metadata not readable" >&2; exit 1; }
ZD_ENV_FILE="$(dirname "$ENV_FILE")/zeroday.env"
[[ -r "$ZD_ENV_FILE" ]] || { echo "error: $ZD_ENV_FILE not found; run deploy/saml/setup.sh first" >&2; exit 1; }
BROKER_URL="$(sed -n 's/^KC_HOSTNAME=//p' "$ENV_FILE")"
ROLE_MAP="$(sed -n 's/^ZERODAY_OIDC_ROLE_MAP=//p' "$ZD_ENV_FILE")"
[[ -n "$BROKER_URL" && -n "$ROLE_MAP" ]] || { echo "error: KC_HOSTNAME or ZERODAY_OIDC_ROLE_MAP missing" >&2; exit 1; }

WORK="$(mktemp -d)"
chmod 700 "$WORK"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/maps"
chmod 700 "$WORK/maps"

# Read the metadata on the host and write the provider definition and the group mappers.
# No secret is involved: the certificate is public and the admin password is never read here.
python3 -I - "$META" "$WORK/idp.json" "$WORK/maps" "$ALIAS" "$DISPLAY_NAME" "$BROKER_URL" \
  "$GROUPS_ATTR" "$ALLOW_HTTP_IDP" "$ROLE_MAP" <<'PY'
import base64, json, os, sys
import xml.etree.ElementTree as ET
meta, out, maps_dir, alias, display, broker_url, groups_attr, allow_http, role_map = sys.argv[1:10]
NS = {"md": "urn:oasis:names:tc:SAML:2.0:metadata", "ds": "http://www.w3.org/2000/09/xmldsig#"}
root = ET.parse(meta).getroot()
if root.tag.split("}")[-1] != "EntityDescriptor":
    sys.exit("error: not an EntityDescriptor (give the IdP metadata XML, not a login page)")
idp_entity = root.get("entityID")
idp = root.find("md:IDPSSODescriptor", NS)
if idp is None:
    sys.exit("error: metadata has no IDPSSODescriptor")
certs = []
for kd in idp.findall("md:KeyDescriptor", NS):
    if kd.get("use", "signing") != "signing":
        continue
    for c in kd.findall(".//ds:X509Certificate", NS):
        certs.append("".join((c.text or "").split()))
if len(certs) != 1:
    sys.exit(f"error: metadata has {len(certs)} signing certificates; exactly one is required")
base64.b64decode(certs[0], validate=True)  # refuse a certificate that is not base64
sso = None
for binding in ("HTTP-Redirect", "HTTP-POST"):
    for svc in idp.findall("md:SingleSignOnService", NS):
        if svc.get("Binding", "").endswith(binding):
            sso = svc.get("Location")
            break
    if sso:
        break
if not sso or not (sso.startswith("https://") or allow_http == "--allow-http-idp"):
    sys.exit("error: the IdP single sign-on address must be https:// (lab tests pass --allow-http-idp)")
definition = {
    "alias": alias,
    "displayName": display,
    "providerId": "saml",
    "enabled": True,
    # The customer IdP is the authority for the email address (verified by the IdP's assertion).
    "trustEmail": True,
    "storeToken": False,
    "addReadTokenRoleOnCreate": False,
    "firstBrokerLoginFlowAlias": "first broker login",
    "config": {
        # Keycloak naming: entityId is the broker (service provider) entity; idpEntityId is the IdP.
        "entityId": f"{broker_url}/realms/zeroday",
        "idpEntityId": idp_entity,
        "singleSignOnServiceUrl": sso,
        "nameIDPolicyFormat": "urn:oasis:names:tc:SAML:1.1:nameid-format:emailAddress",
        "principalType": "EMAIL",
        "signingCertificate": certs[0],
        "validateSignature": "true",
        "wantAssertionsSigned": "true",
        "wantAssertionsEncrypted": "false",
        "wantAuthnRequestsSigned": "false",
        "postBindingResponse": "true",
        "postBindingAuthnRequest": "false",
        "postBindingLogout": "false",
        "signatureAlgorithm": "RSA_SHA256",
        "allowCreate": "true",
        "syncMode": "FORCE",
    },
}
with open(out, "w", encoding="utf-8") as f:
    json.dump(definition, f)
# One group mapper per ZeroDay group: when the assertion's group attribute holds that name, the user
# joins the Keycloak group of the same name (a top-level group, so the claim name is the bare name).
groups = []
for entry in role_map.split(","):
    entry = entry.strip()
    if entry:
        groups.append(entry.split("=", 1)[0].strip())
if not groups:
    sys.exit("error: ZERODAY_OIDC_ROLE_MAP names no group")
for i, group in enumerate(groups):
    mapper = {
        "name": f"zd-group-{group}",
        "identityProviderAlias": alias,
        "identityProviderMapper": "saml-advanced-group-idp-mapper",
        "config": {
            "attributes": json.dumps([{"key": groups_attr, "value": group}]),
            "group": f"/{group}",
            "are.attribute.values.regex": "false",
            "syncMode": "FORCE",
        },
    }
    with open(os.path.join(maps_dir, f"map-{i}.json"), "w", encoding="utf-8") as f:
        json.dump(mapper, f)
print(f"IdP entity: {idp_entity}")
print(f"single sign-on: {sso}")
print("signing certificate: pinned from metadata (1)")
print(f"group mappers: {len(groups)} ({', '.join(groups)})")
PY
chmod 600 "$WORK/idp.json" "$WORK"/maps/*.json

# The remote step runs inside the broker container. The copies are removed on every path.
REMOTE_SCRIPT='
  set -e
  trap "rm -rf /tmp/zd-idp.json /tmp/zd-maps" EXIT
  KCADM=/opt/keycloak/bin/kcadm.sh
  $KCADM config credentials --server http://localhost:8080 --realm master \
    --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD" >/dev/null
  $KCADM create identity-provider/instances -r zeroday -f /tmp/zd-idp.json >/dev/null
  echo "identity provider created in realm zeroday"
  for f in /tmp/zd-maps/*.json; do
    $KCADM create identity-provider/instances/corp-saml/mappers -r zeroday -f "$f" >/dev/null
  done
  for attr in firstName lastName; do
    printf "%s" "{\"name\":\"zd-attr-$attr\",\"identityProviderAlias\":\"corp-saml\",\"identityProviderMapper\":\"saml-user-attribute-idp-mapper\",\"config\":{\"attribute.name\":\"$attr\",\"user.attribute\":\"$attr\",\"syncMode\":\"INHERIT\"}}" > /tmp/zd-attr.json
    $KCADM create identity-provider/instances/corp-saml/mappers -r zeroday -f /tmp/zd-attr.json >/dev/null
    rm -f /tmp/zd-attr.json
  done
  echo "group and attribute mappers created"
  # The first sign-in must not ask the user to review a profile: the email and name come from the
  # assertion sent by the IdP. Keycloak reads this from the Review Profile step of the first broker login flow.
  EID="$($KCADM get "authentication/flows/first%20broker%20login/executions" -r zeroday     --fields id,providerId --format csv --noquotes | grep ",idp-review-profile$" | cut -d, -f1 | head -1)"
  [ -n "$EID" ] || { echo "error: no Review Profile step in the first broker login flow" >&2; exit 1; }
  printf "%s" "{\"alias\":\"zd-no-profile-review\",\"config\":{\"update.profile.on.first.login\":\"off\"}}" > /tmp/zd-review.json
  $KCADM create "authentication/executions/$EID/config" -r zeroday -f /tmp/zd-review.json >/dev/null
  rm -f /tmp/zd-review.json
  echo "first broker login: profile review off"
'

cd "$ROOT"
if [[ -n "$CONTAINER" ]]; then
  podman cp "$WORK/idp.json" "$CONTAINER:/tmp/zd-idp.json"
  podman cp "$WORK/maps" "$CONTAINER:/tmp/zd-maps"
  podman exec "$CONTAINER" sh -c "$REMOTE_SCRIPT"
else
  COMPOSE=(docker compose --env-file "$ENV_FILE" -f docker-compose.yml -f docker-compose.saml.yml)
  "${COMPOSE[@]}" cp "$WORK/idp.json" saml-broker:/tmp/zd-idp.json
  "${COMPOSE[@]}" cp "$WORK/maps" saml-broker:/tmp/zd-maps
  "${COMPOSE[@]}" exec -T saml-broker sh -c "$REMOTE_SCRIPT"
fi
