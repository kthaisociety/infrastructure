# OpenBao snapshots

OpenBao's data lives in one Raft volume on the Dokploy host. If we lose that host, or access to it, the
snapshots are how its data comes back: the static unseal key and the recovery keys in 1Password unlock the
data, but can't recreate it.

| | |
|---|---|
| What | A Raft snapshot of all of OpenBao (`bao operator raft snapshot save`): every secret, policy, login and token |
| When | When the `openbao-snapshots` compose starts, then every 6 hours |
| Kept | 30 days |
| Where | GleSYS instance `openbao-snapshots`, bucket `kthais-openbao-snapshots`, `openbao-<UTC time>.snap` |
| Locked | Each snapshot for 14 days after it's written (Object Lock, Compliance mode): nobody can delete it before then, us included |
| Encrypted | By OpenBao, with the static unseal key. A snapshot is useless without the key, which is only on the host and in 1Password |

## How it's built

| Where | What |
|---|---|
| `terraform/glesys/main.tf` | The `openbao-snapshots` instance and the credential the upload uses |
| `terraform/openbao/snapshots.tf` | A token that can only take snapshots, and the credential, at `secret/infrastructure/production`. The `infrastructure-production` provider's token, which can read only that path |
| `terraform/dokploy/snapshots.tf` | The `infrastructure-production` vault provider, and the `openbao-snapshots` compose in the `infrastructure` project |

The compose has two services that share a volume:

- **`snapshot`** (`openbao/openbao`, the server's version) saves a snapshot over `dokploy-network`. It
  writes to a `.part` file first, so a failed snapshot is never uploaded.
- **`upload`** (`rclone/rclone`) moves finished snapshots to the bucket every 5 minutes, then deletes
  snapshots older than 30 days.

Their env holds only `${{vault.infrastructure-production.…}}` references, which Dokploy resolves when it
deploys the compose. `terraform/dokploy` makes the provider and the compose only once OpenBao is
initialized and `terraform/openbao` has made the provider's token, so a disaster recovery deploys OpenBao alone.

**A new snapshot token reaches the compose only on its next deploy.** The token is periodic and
renewed by every `terraform/openbao` apply, so normally it never changes. If it's ever replaced, redeploy
the `openbao-snapshots` compose in Dokploy.

## The bucket

Made by hand, once, before the compose first deploys. Buckets aren't in the GleSYS API, the upload is
told not to create one, and Object Lock can only be turned on when a bucket is created. The same steps as
[database-backups.md](database-backups.md#the-bucket), with this bucket's name: make a temporary
credential on the `openbao-snapshots` instance in the GleSYS UI, define `s3api` from that doc, then:

```sh
B=kthais-openbao-snapshots
s3api create-bucket --bucket $B --object-lock-enabled-for-bucket
s3api put-object-lock-configuration --bucket $B --object-lock-configuration \
  '{"ObjectLockEnabled": "Enabled", "Rule": {"DefaultRetention": {"Mode": "COMPLIANCE", "Days": 14}}}'
s3api put-bucket-lifecycle-configuration --bucket $B --lifecycle-configuration '{"Rules": [{
  "ID": "snapshots-deleted", "Status": "Enabled", "Filter": {"Prefix": ""},
  "NoncurrentVersionExpiration": {"NoncurrentDays": 1},
  "Expiration": {"ExpiredObjectDeleteMarker": true},
  "AbortIncompleteMultipartUpload": {"DaysAfterInitiation": 1}}]}'
s3api get-object-lock-configuration --bucket $B        # COMPLIANCE, 14 days
s3api get-bucket-lifecycle-configuration --bucket $B   # the rule
unset S3_KEY S3_SECRET
```

Then delete the temporary credential.

**Why the lock:** the upload's credential has full access to its instance (GleSYS can't scope it), so
whoever gets it, or the host, could otherwise delete every snapshot. With the lock, the last 14 days of
snapshots survive that.

## Checking it works

- Dokploy → `infrastructure` → `openbao-snapshots` → Logs: `snapshot: /snapshots/openbao-….snap`, and no
  `FAILED` lines from either service.
- The bucket has a snapshot newer than 6 hours: `s3api list-objects-v2 --bucket kthais-openbao-snapshots`.
- To take one now: restart the `snapshot` service in Dokploy.

## Restoring

To test a snapshot without touching the live OpenBao, use a throwaway OpenBao with no network:
[openbao-deploy.md](openbao-deploy.md), step E3.

After a disaster, on a fresh host (see [plan.md](plan.md#bootstrap-order), "After a disaster"). Each
`tofu` run is Actions → tofu → Run workflow; a disaster recovery stage also needs `confirm` set to
`disaster-recovery`.

1. Put the unseal key from 1Password on the host (openbao-deploy.md, A4). When moving to a new host,
   point `synapse.aisociety.se` at it first.
2. Run `tofu` with stage **`1-install-private`**. OpenBao is deployed off `dokploy-network` and unrouted.
3. Download the newest snapshot from the bucket and copy it into the OpenBao container.
4. Inside the container (`BAO_ADDR=http://127.0.0.1:8200`):
   - `bao operator init -recovery-shares=1 -recovery-threshold=1` gives a throwaway root token;
   - log in with it;
   - `bao operator raft snapshot restore -force <file>`.

   `bao status` should show Sealed false. The restore brings back the original recovery keys, CI's login
   and the admins, and the throwaway root token stops working.
5. Run `tofu` with stage **`2-turn-on-route`**. OpenBao is back on `dokploy-network` and routed.
6. When moving to a new host, point `bao.kthais.com` at it, and check that
   `https://bao.kthais.com/v1/sys/health` answers from the new one.
7. Run `tofu` with stage **`off`**: `terraform/openbao`, then `terraform/dokploy`, which brings back the
   `openbao-snapshots` compose.
