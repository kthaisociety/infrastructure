# MLflow's sign-in secrets (IT-36, docs/mlflow.md), at secret/mlflow/production/database/mlflow-auth. The
# compose in terraform/dokploy/mlflow.tf reads them through the mlflow-production vault provider:
#
#   ADMIN_PASSWORD    the password of MLflow's `admin` user. MLflow uses it only the first time it starts
#                     with an empty user store; after that it changes only through MLflow's API.
#   FLASK_SECRET_KEY  MLflow's basic-auth app refuses to start without it (CSRF on its sign-up form).
#
# Under database/, because the project's policy reads that (modules/project-secrets) and people can only
# read it (infra-admin, main.tf): a hand edit would change OpenBao and not MLflow. deployments' CI can write
# database/* of every project in projects.yaml too (deployments.tf), but only does for the engines of a
# deployments project of the same name (database/postgres, …), and there's no mlflow project there.
#
# Generated here and kept only in OpenBao: ephemeral and write-only, so in no plan, no state and no git.
# Written once (version 1): a new admin password here would change OpenBao and not MLflow.

ephemeral "random_password" "mlflow_admin" {
  length = 32
  # Letters and digits: no quoting trouble in a shell or an env file.
  special = false
}

ephemeral "random_password" "mlflow_flask_secret_key" {
  length  = 64
  special = false
}

resource "vault_kv_secret_v2" "mlflow_auth" {
  mount = vault_mount.secret.path
  name  = "mlflow/production/database/mlflow-auth"
  data_json_wo = jsonencode({
    ADMIN_PASSWORD   = ephemeral.random_password.mlflow_admin.result
    FLASK_SECRET_KEY = ephemeral.random_password.mlflow_flask_secret_key.result
  })
  data_json_wo_version = 1

  lifecycle {
    prevent_destroy = true
  }
}
