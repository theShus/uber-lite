
ephemeral "random_password" "db" { # <-- this generates a hashed string to use in the password secert for each app for Postgres access
  for_each = local.databases
  length   = 32
  special  = false # URL-safe: it ends up inside a postgresql:// URL (17.5)
}

resource "aws_secretsmanager_secret" "db" { # <-- this is an empty box that we will put the above generated pass into (and version it)
  for_each                = local.databases
  name                    = "uber-lite/${var.env}/db/${each.key}"
  description             = "Postgres login for ${each.value} (database ${each.key})"
  recovery_window_in_days = 0 # lab: deleted at once by make down, so the next make up can reuse the name
}

resource "aws_secretsmanager_secret_version" "db" { # <-- this is where we put in the pass into the box and version it
  for_each  = local.databases
  secret_id = aws_secretsmanager_secret.db[each.key].id
  # The JSON shape AWS uses for database secrets (its rotation functions expect these keys).
  # Write-only: Terraform can't see it change. If the instance were ever replaced (a new host),
  # bump the versions so the secrets are written again.
  secret_string_wo = jsonencode({
    engine   = "postgres"
    host     = aws_db_instance.this.address # RDS address
    port     = aws_db_instance.this.port
    dbname   = each.key                                      # rides
    username = each.key                                      # rides
    password = ephemeral.random_password.db[each.key].result # password
  })

  secret_string_wo_version = var.db_password_versions[each.key]
}
