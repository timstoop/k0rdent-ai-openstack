# Keycloak — realm, groups, users and clients (manual setup)

Keycloak is the single identity provider for the tooling stack. **MSR and JupyterHub do not own
users.** They are OIDC clients of one realm, so one account logs a person into every service, and
what they are allowed to do is decided by **group membership** — not by per-service configuration.

```
              ┌────────── Keycloak realm: ${KEYCLOAK_REALM} ──────────────┐
              │                                                           │
 one account  │  users ──► groups ──► `groups` claim ──► clients           │
              │            ├── students                 ├── jupyterhub     │
              │            ├── researchers             └── msr            │
              │            └── admins                                      │
              └───────────────────────────────────────────────────────────┘
                              │                        │
             MSR: oidc_admin_group ──┘   JupyterHub: allowed_groups / admin_groups
```

| Group | JupyterHub | MSR |
|-------|-----------|-----|
| `students` | can log in (`allowed_groups`) | auto-onboarded as a normal user |
| `researchers` | can log in (`allowed_groups`) | auto-onboarded as a normal user |
| `admins` | Hub admin (`admin_groups`) | system admin (`oidc_admin_group`) |

`admins` is listed in JupyterHub's `allowed_groups` **as well as** `admin_groups`: `allowed_groups`
is what gets a user through the door, and it is matched literally against short group names, so being
only in `admins` would otherwise be rejected.

---

## ⚠️ Keycloak is served under `/auth` — every OIDC URL needs it

The `keycloakx` chart sets a relative path, so the endpoints are **not** at the domain root. This is
the single most likely thing to break a client, because the failure looks like a bad registration:

```bash
set -a; source .env; set +a
curl -so /dev/null -w '%{http_code}\n' "https://${KEYCLOAK_FQDN}/realms/${KEYCLOAK_REALM}/.well-known/openid-configuration"       # 404
curl -so /dev/null -w '%{http_code}\n' "https://${KEYCLOAK_FQDN}/auth/realms/${KEYCLOAK_REALM}/.well-known/openid-configuration"  # 200
```

Keycloak reports its own issuer the same way:

```bash
curl -s "${KEYCLOAK_ISSUER}/.well-known/openid-configuration" | jq -r .issuer
# echoes ${KEYCLOAK_ISSUER} back — i.e. .../auth/realms/<realm>, with the /auth segment
```

So the correct endpoint table is (`${KEYCLOAK_REALM}` and `${KEYCLOAK_FQDN}` come from `.env`):

| Endpoint | URL |
|----------|-----|
| Discovery | `https://${KEYCLOAK_FQDN}/auth/realms/${KEYCLOAK_REALM}/.well-known/openid-configuration` |
| Authorize | `https://${KEYCLOAK_FQDN}/auth/realms/${KEYCLOAK_REALM}/protocol/openid-connect/auth` |
| Token | `https://${KEYCLOAK_FQDN}/auth/realms/${KEYCLOAK_REALM}/protocol/openid-connect/token` |
| Userinfo | `https://${KEYCLOAK_FQDN}/auth/realms/${KEYCLOAK_REALM}/protocol/openid-connect/userinfo` |
| Admin console | `https://${KEYCLOAK_FQDN}/auth/admin/` |

You never type these into a manifest by hand — the MCS files build all three from `${KEYCLOAK_ISSUER}`
in `.env`, which must therefore be set to `https://${KEYCLOAK_FQDN}/auth/realms/${KEYCLOAK_REALM}`.

---

## 1. Create the realm

1. Log in to `https://${KEYCLOAK_FQDN}/auth/admin/` as `${KEYCLOAK_ADMIN_USER}` with `${KEYCLOAK_ADMIN_PASSWORD}`.
2. Click the realm dropdown at the top left → **Create realm**.
3. **Name**: the value of `KEYCLOAK_REALM` in `.env`
4. **Create**.

> Already done in this deployment — the realm exists. Keep the rest of this document as the record of
> how it was built, and re-read §6 (the groups mapper), which is the step most often missed.

## 2. Create the groups

In the realm → **Groups** → **Create group**, three times:

- `students`
- `researchers`
- `admins`

## 3. Create the users

This is the procedure you repeat for every person who needs access. **Nothing outside Keycloak
changes** — no manifest edit, no MCS re-apply, no restart. The account materialises in each service
the first time they log in (MSR auto-onboards via `oidc_auto_onboard`; JupyterHub creates the record
on the first OAuth callback).

### 3.1 Create the account

1. Make sure the realm selector at the top left shows **your realm**, not `master` — a user created in
   `master` is a Keycloak administrator and cannot log in to any of these services.
2. **Users** → **Add user**.
3. Fill in:

   | Field | Value | Notes |
   |-------|-------|-------|
   | Username | e.g. `student` | This is what lands in the `preferred_username` claim, so it becomes the username **inside** JupyterHub and MSR. Lowercase, no spaces. |
   | Email | the person's work address | Optional but recommended — MSR shows it on the user profile |
   | Email verified | **ON** | Leave OFF and the user hits a "verify your email" wall on first login |
   | First name / Last name | e.g. `Test` / `Student` | Display only |
   | Required user actions | *leave empty* | Adding `Update Password` here forces a change at first login — see 3.2 |
   | Groups | *skip for now* | Done in 3.3, which is clearer to verify |

4. **Create**.

### 3.2 Set the password

1. On the user you just created → **Credentials** tab → **Set password**.
2. Fill in:

   | Field | Value |
   |-------|-------|
   | Password | the password |
   | Confirm password | the same |
   | Temporary | **OFF** |

3. **Save** → **Save password** in the confirmation dialog.

> **Temporary: OFF** means the user logs straight in. Set it **ON** if you want Keycloak to force a
> password change on first login — the more sensible choice for real users, since you had to
> communicate the initial password to them somehow. Either way it does not affect the services.

### 3.3 Join the groups — this is what grants access

Group membership is the *only* thing that decides what a user can do. A user in no group can
authenticate against Keycloak and will still be **rejected by JupyterHub** and land as a
permissionless MSR account.

1. On the user → **Groups** tab → **Join Group**.
2. Tick the group(s) → **Join**.

| Person | Groups to join | Result |
|--------|----------------|--------|
| A student | `students` | JupyterHub login; normal MSR user |
| A researcher | `researchers` | JupyterHub login; normal MSR user |
| An administrator | `admins` **and** `students` *or* `researchers` | JupyterHub **admin**; MSR **system admin** |

> ⚠️ **An admin needs two groups.** `admins` alone is not enough: JupyterHub checks
> `allowed_groups` (`students`, `researchers`, `admins`) to let anyone in at all, and `admin_groups`
> (`admins`) only to decide who is privileged. This deployment includes `admins` in `allowed_groups`
> too, so a single membership does work — but joining a second group makes the intent explicit and
> survives someone tightening `allowed_groups` later.

### 3.4 Worked example — the two accounts in this deployment

| # | Username | Email verified | Temporary password | Groups |
|---|----------|----------------|--------------------|--------|
| 1 | `student` | ON | OFF | `students` |
| 2 | `researcher` | ON | OFF | `researchers` |

### 3.5 Check the user before handing over credentials

In the admin console: **Clients** → `jupyterhub` → **Client scopes** tab → **Evaluate** sub-tab →
enter the username in **User** → **Generated user info**. Expect:

```json
{ "preferred_username": "researcher", "groups": ["researchers"] }
```

If `groups` is missing, §6 has not been applied to that client and the user will be refused. If it
reads `/researchers` instead of `researchers`, **Full group path** is still ON.

### 3.6 Removing or suspending access

- **Suspend**: **Users** → the user → **Enabled: OFF**. Blocks new logins everywhere immediately;
  existing JupyterHub sessions last until their token expires.
- **Downgrade**: **Groups** tab → leave the group. Removes the entitlement at the next login.
- **Delete**: **Users** → **Delete**. The account disappears from Keycloak, but the *already
  onboarded* records inside MSR and JupyterHub remain — delete those in each service if you need the
  user gone completely.

## 4. Create the JupyterHub client

**Clients** → **Create client**:

| Field | Value |
|-------|-------|
| Client type | OpenID Connect |
| Client ID | `jupyterhub` |
| *Next* → Client authentication | **ON** (this makes it confidential, so it has a secret) |
| *Next* → Valid redirect URIs | `https://${JUPYTERHUB_FQDN}/hub/oauth_callback` |
| Valid post logout redirect URIs | `https://${JUPYTERHUB_FQDN}` |
| Web origins | `https://${JUPYTERHUB_FQDN}` |

**Save**, then **Credentials** tab → copy the **Client secret** into `.env` as
**`JUPYTERHUB_OIDC_CLIENT_SECRET`** (that exact name — it is what the MCS renders).

> The redirect URI is fixed by JupyterHub (`/hub/oauth_callback`); it is not a free choice.

## 5. Create the MSR client

**Clients** → **Create client**:

| Field | Value |
|-------|-------|
| Client type | OpenID Connect |
| Client ID | `msr` |
| *Next* → Client authentication | **ON** |
| *Next* → Valid redirect URIs | `https://${MSR_FQDN}/c/oidc/callback` |
| Web origins | `https://${MSR_FQDN}` |

**Save**, then **Credentials** tab → copy the **Client secret** into `.env` as
**`MSR_OIDC_CLIENT_SECRET`**.

> The redirect URI is fixed by MSR/Harbor (`/c/oidc/callback`).

## 6. Add the `groups` mapper — do not skip this

Keycloak 26 ships **no** `groups` client scope (the stock scopes are `acr address basic email
microprofile-jwt offline_access organization phone profile role_list roles saml_organization
service_account web-origins`), and this realm has none either. Without a `groups` claim:

- **JupyterHub denies every login** — `allowed_groups` matches nothing, and
- **MSR onboards everyone as a plain user** and nobody ever becomes admin.

For **each** client (`jupyterhub` and `msr`):

**Clients** → *the client* → **Client scopes** tab → ***&lt;client&gt;*-dedicated** → **Add mapper** →
**By configuration** → **Group Membership**:

| Field | Value |
|-------|-------|
| Name | `groups` |
| Token Claim Name | `groups` |
| Full group path | **OFF** |
| Add to userinfo | **ON** ← the one that actually matters (see below) |
| Add to ID token / Add to access token | **ON** |

**Save.**

**Add to userinfo** is the critical toggle. JupyterHub reads groups via
`auth_state_groups_key: oauth_user.groups`, and `oauth_user` is where oauthenticator stores the
**userinfo response** — so with that toggle off, the claim can be present in both tokens and
JupyterHub will still see no groups and refuse every login. MSR reads its `oidc_groups_claim` from the
userinfo response too. The token toggles are harmless and useful for debugging.

`Full group path: OFF` matters — it makes the claim carry short names (`researchers`) rather than
paths (`/researchers`), which is what `allowed_groups`, `admin_groups` and `oidc_admin_group` are
compared against.

## 7. Verify the whole chain

Do this once after §6, and per user via §3.5. Run the mapper check against **both** clients — the
mapper lives on each client's dedicated scope, so applying it to `jupyterhub` does nothing for `msr`:

**Clients** → `jupyterhub` (then repeat for `msr`) → **Client scopes** tab → **Evaluate** sub-tab →
pick a user → **Generated user info**. Expect `groups` to be present with short names. If it is
missing, §6 was not applied to *that* client; if it reads `/researchers`, **Full group path** is
still ON.

Then confirm the discovery document is reachable with the `/auth` path — the services read their
endpoints from it:

```bash
set -a; source .env; set +a
curl -s "${KEYCLOAK_ISSUER}/.well-known/openid-configuration" | jq -r .issuer   # == ${KEYCLOAK_ISSUER}
```

---

## Values this produces, and where they go

| `.env` variable | Value for this deployment | Consumed by |
|-----------------|---------------------------|-------------|
| `KEYCLOAK_REALM` | *(see `.env` — not recorded here)* | both MCS files, via `KEYCLOAK_ISSUER` |
| `KEYCLOAK_ISSUER` | `https://${KEYCLOAK_FQDN}/auth/realms/${KEYCLOAK_REALM}` — note `/auth` | MSR `oidc_endpoint`; JupyterHub authorize/token/userinfo URLs |
| `KEYCLOAK_STUDENTS_GROUP` | `students` | JupyterHub `allowed_groups` |
| `KEYCLOAK_RESEARCHERS_GROUP` | `researchers` | JupyterHub `allowed_groups` |
| `KEYCLOAK_ADMINS_GROUP` | `admins` | JupyterHub `admin_groups` + `allowed_groups`; MSR `oidc_admin_group` |
| `JUPYTERHUB_OIDC_CLIENT_ID` / `_SECRET` | `jupyterhub` / from §4 **Credentials** tab | JupyterHub MCS |
| `MSR_OIDC_CLIENT_ID` / `_SECRET` | `msr` / from §5 **Credentials** tab | MSR MCS |

After changing any of these in `.env`, re-render and re-apply the affected MCS from the **management**
cluster — the services read them only at deploy time:

```bash
export KUBECONFIG=kubeconfigs/management
set -a; source .env; set +a
envsubst < k0rdent/03-services/multiclusterservices/jupyterhub.yaml \
  > k0rdent/rendered/multiclusterservices/jupyterhub.yaml
kubectl apply -f k0rdent/rendered/multiclusterservices/jupyterhub.yaml
```

## Adding another service later

1. New client in the realm with that app's redirect URI + **Client authentication: ON**.
2. Add the same **Group Membership** mapper (§6) to its dedicated scope.
3. Point the app at `${KEYCLOAK_ISSUER}`, username claim `preferred_username`, groups claim `groups`.
4. Reuse `students` / `researchers` / `admins` — no new user administration.

---

## What is NOT managed here

The running Keycloak install is fine and nothing in this directory changes it. For the record:

- `--proxy-headers=xforwarded` + `--hostname-strict=false` are working — the discovery document
  already returns `https://` URLs behind Traefik, so no `--hostname` pin is needed.
- HTTPS is Traefik's shared wildcard cert; Keycloak has no certificate of its own.
- The H2 file DB on the `csi-cinder-sc-retain` PVC caps Keycloak at **one replica**. Move to
  PostgreSQL before it carries real users or federates AD — that is a change to the Keycloak MCS.
