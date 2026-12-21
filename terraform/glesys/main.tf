# GleSYS object storage. Credentials have full access to their whole instance, so each consumer gets
# its own instance: a leaked key for one can't touch the others.
#
# Buckets and consumers' credentials aren't managed here unless noted: buckets aren't in the GleSYS
# API, and existing credentials can't be imported. Apps' storage, buckets included, is in storage.tf.
#
# Every instance is prevent_destroy: they hold state, backups and live data.

# --- State -------------------------------------------------------------------

# Created by hand together with the kthais-tfstate bucket and CI's credential. CI's credential stays
# hand-made: OpenTofu managing the key it runs with would be circular. Rotate it by hand.
resource "glesys_objectstorage_instance" "tfstate" {
  datacenter  = var.datacenter
  description = "kthais-tfstates"

  lifecycle {
    prevent_destroy = true
  }
}

# --- OpenBao snapshots -------------------------------------------------------

resource "glesys_objectstorage_instance" "openbao_snapshots" {
  datacenter  = var.datacenter
  description = "openbao-snapshots"

  lifecycle {
    prevent_destroy = true
  }
}

# Used by OpenBao's snapshot upload (terraform/dokploy/snapshots.tf), into the kthais-openbao-snapshots
# bucket, made by hand with Object Lock (docs/openbao-snapshots.md).
resource "glesys_objectstorage_credential" "openbao_snapshots" {
  instanceid  = glesys_objectstorage_instance.openbao_snapshots.id
  description = "openbao snapshot sidecar"
}

# --- Database backups --------------------------------------------------------

# Dokploy's backups of the production databases (docs/database-backups.md), in the
# kthais-database-backups bucket, made by hand.
resource "glesys_objectstorage_instance" "database_backups" {
  datacenter  = var.datacenter
  description = "database-backups"

  lifecycle {
    prevent_destroy = true
  }
}

# Used by Dokploy's database-backups destination (terraform/dokploy/core.tf).
resource "glesys_objectstorage_credential" "database_backups" {
  instanceid  = glesys_objectstorage_instance.database_backups.id
  description = "dokploy database backups"
}

# --- Existing app storage ----------------------------------------------------

# Dokploy's backup destination for the website's Postgres.
resource "glesys_objectstorage_instance" "website_psql_backups" {
  datacenter  = var.datacenter
  description = "website-psql-backups"

  lifecycle {
    prevent_destroy = true
  }
}

# Mattermost's own backups.
resource "glesys_objectstorage_instance" "mattermost_backups" {
  datacenter  = var.datacenter
  description = "mattermost-backups"

  lifecycle {
    prevent_destroy = true
  }
}

# Mattermost's live file uploads. Production data, not a backup.
resource "glesys_objectstorage_instance" "mattermost_file_storage" {
  datacenter  = var.datacenter
  description = "mattermost-file-storage"

  lifecycle {
    prevent_destroy = true
  }
}
