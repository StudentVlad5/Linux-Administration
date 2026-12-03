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

  values = [
    templatefile("${path.module}/charts/values.yaml", {
      repo_url         = var.repo_url
      target_revision  = var.target_revision
      chart_path       = var.chart_path
      image_repository = var.ecr_repository_url
      db_host          = var.db_host
      db_port          = var.db_port
      db_name          = var.db_name
      db_user          = var.db_user
    })
  ]
}
