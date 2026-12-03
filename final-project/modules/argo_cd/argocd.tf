resource "kubernetes_secret" "django_db_credentials" {
  metadata {
    name      = "django-db-credentials"
    namespace = "default"
  }

  data = {
    SECRET_KEY        = var.django_secret_key
    POSTGRES_PASSWORD = var.db_password
  }

  type = "Opaque"
}

resource "helm_release" "argocd" {
  name             = "argocd"
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  namespace        = var.namespace
  create_namespace = true
  timeout          = 600

  values = [
    file("${path.module}/values.yaml")
  ]
}

resource "helm_release" "argocd_apps" {
  name       = "argocd-apps"
  chart      = "${path.module}/charts"
  namespace  = var.namespace
  depends_on = [helm_release.argocd, kubernetes_secret.django_db_credentials]

  set {
    name  = "repoURL"
    value = var.repo_url
  }

  set {
    name  = "targetRevision"
    value = var.target_revision
  }

  set {
    name  = "path"
    value = var.chart_path
  }

  set {
    name  = "imageRepository"
    value = var.ecr_repository_url
  }

  set {
    name  = "dbHost"
    value = var.db_host
  }

  set {
    name  = "dbPort"
    value = var.db_port
  }

  set {
    name  = "dbName"
    value = var.db_name
  }

  set {
    name  = "dbUser"
    value = var.db_user
  }
}
