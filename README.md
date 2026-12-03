# CI/CD, GitOps та Моніторинг розгортання Django-застосунку в AWS EKS з Amazon RDS / Aurora

### Фінальний проєкт: Terraform (S3 Backend, VPC, ECR, EKS, RDS/Aurora) · Jenkins · Kaniko · Helm · Argo CD · Prometheus & Grafana

---

## 1. Опис проєкту

Фінальний проєкт демонструє повний цикл побудови відмовостійкої хмарної інфраструктури, автоматизованої доставки (**CI/CD + GitOps**) та моніторингу в реальному часі для вебзастосунку на **Django** в **Amazon EKS** із використанням керованої реляційної бази даних **Amazon RDS / Aurora**.

### Ключові компоненти архітектури
- **Terraform Remote State (`bootstrap/` + `backend.tf`):** відокремлений bootstrap-етап створення шифрованого S3-бакета та таблиці блокувань DynamoDB (`modules/s3-backend`), після якого основна інфраструктура зберігає стан віддалено у S3.
- **Мережева ізоляція (`modules/vpc`):** VPC `10.0.0.0/16` із публічними підмережами (для зовнішніх AWS Load Balancers та NAT Gateway) і приватними підмережами (для EKS Worker Nodes та баз даних RDS/Aurora).
- **Amazon EKS (`modules/eks`):** кластер Kubernetes `lesson-8-eks` (`us-west-2`), група вузлів `m7i-flex.large` у **приватних підмережах**, OIDC Provider + IRSA ролі для `aws-ebs-csi-driver` (встановлений як `aws_eks_addon`) та `jenkins`, а також `metrics-server` для HPA.
- **Amazon RDS / Aurora (`modules/rds`):** універсальний модуль, що перемикається між класичним інстансом `aws_db_instance` та кластером `aws_rds_cluster` через прапор `use_aurora`, автоматично налаштовуючи мережеву ізоляцію (`DB Subnet Group`, `Security Group` із доступом лише від Security Group кластера EKS) та параметри рушія (`DB Parameter Group`).
- **CI (Jenkins + Kaniko):** декларативний пайплайн `app/Jenkinsfile` збирає production-образ Django (**Gunicorn**) усередині динамічного Kubernetes-пода без Docker-in-Docker, пушить його в динамічно переданий **Amazon ECR** та оновлює тег образу у `charts/django-app/values.yaml`.
- **CD / GitOps (Argo CD + Helm):** декларативна синхронізація Helm-чарту `final-project/charts/django-app` із гілки `final-project`. Endpoint RDS, URL репозиторію ECR та Kubernetes Secret із паролем БД (`django-db-credentials`) передаються динамічно без зберігання секретів у Git.
- **Observability & Monitoring (`modules/monitoring` + HPA):** `kube-prometheus-stack` (Prometheus, Grafana, Node Exporter, Alertmanager) та `HorizontalPodAutoscaler` (1–6 подів Django за CPU 70%).

### Стек технологій

| Категорія | Технології / сервіси |
|---|---|
| **Cloud & Network** | AWS (`us-west-2`), VPC (Public/Private Subnets), Internet Gateway, NAT Gateway, Security Groups |
| **Compute & Orchestration** | Amazon EKS (`m7i-flex.large` × 3 у приватних підмережах), Kubernetes HPA (1–6 подів), AWS EBS CSI Driver (IRSA Add-on), Metrics Server |
| **Managed Database** | Amazon RDS (PostgreSQL / MySQL), Amazon Aurora (PostgreSQL / MySQL) |
| **Infrastructure as Code** | Terraform `>= 1.5.0`, S3 + DynamoDB Remote State Backend |
| **Container Registry & Build** | Amazon ECR (Image Scanning), Docker, Kaniko |
| **CI/CD & GitOps** | Jenkins (JCasC, Job DSL, Kubernetes Plugin), Argo CD, Helm |
| **Monitoring & Alerting** | Prometheus, Grafana, Alertmanager, Node Exporter, Kube-State-Metrics (`kube-prometheus-stack`) |
| **Application** | Python 3.11, Django 5.x, Gunicorn, `psycopg2-binary` |

---

## 2. Архітектура та потік CI/CD

### 2.1. Взаємодія компонентів інфраструктури

```text
                       ┌──────────────────────────────────────────────────┐
                       │                  AWS Cloud (us-west-2)           │
                       │                                                  │
  Developer ──push──► GitHub (branch: final-project)                      │
                       │        │                             ▲           │
                       │        ▼ (Webhook / Poll)            │ (git push)│
                       │   ┌─────────┐   Kaniko Build         │           │
                       │   │ Jenkins │ ───────────────────────┼──► ECR    │
                       │   └─────────┘                        │           │
                       │        │                             │           │
                       │        ▼ (GitOps Sync + Helm Params) │           │
                       │   ┌─────────┐                        │           │
                       │   │ Argo CD │ ───────────────────────┘           │
                       │   └────┬────┘                                    │
                       │        ▼                                         │
                       │   ┌──────────────────────────────────────────┐   │
                       │   │ Amazon EKS (3x m7i-flex.large, Private)  │   │
                       │   │  ├─ Django Pods (Gunicorn + HPA + Probes)│   │
                       │   │  └─ Prometheus + Grafana + Alertmanager  │   │
                       │   └──────────────┬───────────────────────────┘   │
                       │                  │ TCP 5432 / 3306 (EKS SG only) │
                       │                  ▼                               │
                       │   ┌──────────────────────────────────────────┐   │
                       │   │ Amazon RDS / Aurora (Private Subnets)    │   │
                       │   │  ├─ aws_db_subnet_group                  │   │
                       │   │  ├─ aws_security_group                   │   │
                       │   │  └─ aws_db_parameter_group               │   │
                       │   └──────────────────────────────────────────┘   │
                       └──────────────────────────────────────────────────┘
```

### 2.2. Послідовність роботи CI/CD та моніторингу
1. Розробник надсилає зміни до гілки `final-project` у GitHub.
2. **Jenkins** запускає Pipeline `django-app-ci`, створюючи динамічний Kubernetes Agent Pod (`kaniko-git`).
3. Контейнер **Kaniko** збирає Docker-образ із директорії `final-project/app` (`Gunicorn` WSGI) та публікує його в **Amazon ECR** (`${ECR_REPOSITORY_URL}:${BUILD_NUMBER}`).
4. Git-контейнер оновлює `image.tag` у файлі `final-project/charts/django-app/values.yaml` і комітить зміни у гілку `final-project`.
5. **Argo CD** відстежує гілку `final-project` та синхронізує Helm-реліз `django-app` у namespace `default`, динамічно передаючи актуальні `image.repository`, `externalDatabase.host` та секрет `django-db-credentials`.
6. Поди Django проходять `readinessProbe` / `livenessProbe`, підключаються безпосередньо до керованої бази даних **Amazon RDS** та віддають метрики в **Prometheus / Grafana**.

---

## 3. Структура проєкту

```text
Linux-Administration/
├── .gitignore
├── .vscode/
│   └── settings.json
├── README.md                            # Кореневий опис репозиторію з посиланням на фінальний проєкт
└── final-project/
    ├── .terraform.lock.hcl
    ├── backend.tf                       # Активна конфігурація віддаленого S3 + DynamoDB backend
    ├── main.tf                          # Головний файл оркестрації Terraform-модулів
    ├── outputs.tf                       # Загальні виводи інфраструктури (VPC, EKS, ECR, RDS, Argo CD)
    ├── readme.md                        # Документація проєкту, інструкція з розгортання та моніторингу
    ├── variables.tf                     # Вхідні змінні кореневого модуля (github_token, db_password, django_secret_key)
    ├── bootstrap/
    │   └── main.tf                      # Bootstrap-етап створення S3-бакета та таблиці DynamoDB
    ├── app/
    │   ├── config/
    │   │   ├── __init__.py
    │   │   ├── asgi.py
    │   │   ├── settings.py              # Конфігурація Django та підключення до PostgreSQL через env
    │   │   ├── urls.py
    │   │   └── wsgi.py
    │   ├── .dockerignore
    │   ├── .env.example
    │   ├── .gitignore
    │   ├── Dockerfile                   # Production Docker-образ Django-застосунку (Python 3.11 + Gunicorn)
    │   ├── Jenkinsfile                  # Декларативний CI-пайплайн (Kaniko build + Helm tag update)
    │   ├── manage.py
    │   └── requirements.txt             # Django, psycopg2-binary, gunicorn
    ├── charts/
    │   └── django-app/
    │       ├── templates/
    │       │   ├── configmap.yaml       # Змінні підключення до зовнішнього RDS або локальної БД
    │       │   ├── deployment.yaml      # Deployment для Django-контейнерів (Gunicorn, existingSecret, probes)
    │       │   ├── hpa.yaml             # HorizontalPodAutoscaler (1–6 подів за CPU 70%)
    │       │   ├── postgres.yaml        # Умовний локальний PostgreSQL (вимкнений при externalDatabase.enabled=true)
    │       │   ├── secret.yaml          # Резервний Secret для локального розгортання
    │       │   └── service.yaml         # Service типу LoadBalancer (AWS ELB у публічних підмережах)
    │       ├── Chart.yaml               # Метадані Helm-чарту застосунку
    │       └── values.yaml              # Безпечні значення за замовчуванням без секретів у Git
    └── modules/
        ├── argo_cd/
        │   ├── charts/
        │   │   ├── templates/
        │   │   │   ├── application.yaml # Argo CD Application з динамічними Helm-параметрами (ECR, RDS, Secret)
        │   │   │   └── repository.yaml  # Декларативна реєстрація Git-репозиторію в Argo CD
        │   │   ├── Chart.yaml
        │   │   └── values.yaml          # Цільова гілка final-project та шлях до чарту
        │   ├── argocd.tf                # Розгортання Argo CD, Kubernetes Secret для БД та чарту застосунків
        │   ├── outputs.tf
        │   ├── providers.tf
        │   ├── values.yaml
        │   └── variables.tf
        ├── ecr/
        │   ├── ecr.tf                   # Приватний реєстр Amazon ECR з image scanning
        │   ├── outputs.tf
        │   └── variables.tf
        ├── eks/
        │   ├── aws_ebs_csi_driver.tf    # OIDC/IRSA роль та aws_eks_addon для AWS EBS CSI Driver
        │   ├── eks.tf                   # Кластер Amazon EKS та Private Managed Node Group (m7i-flex.large)
        │   ├── jenkins_ecr_irsa.tf      # IRSA роль для доступу Jenkins до ECR
        │   ├── metrics_server.tf        # Встановлення Kubernetes Metrics Server для роботи HPA
        │   ├── outputs.tf
        │   └── variables.tf
        ├── jenkins/
        │   ├── jenkins.tf               # Розгортання Jenkins через Helm та Secret для GitHub
        │   ├── outputs.tf
        │   ├── providers.tf
        │   ├── values.yaml              # JCasC (ECR_REPOSITORY_URL, credentials), Job DSL, Pod Templates
        │   └── variables.tf
        ├── monitoring/
        │   ├── monitoring.tf            # Розгортання kube-prometheus-stack через Helm
        │   ├── outputs.tf
        │   ├── providers.tf
        │   ├── values.yaml              # Конфігурація Prometheus, Grafana, Node Exporter та Alertmanager
        │   └── variables.tf
        ├── rds/                         # Універсальний модуль керованих баз даних (RDS / Aurora)
        │   ├── aurora.tf                # Aurora Cluster, Cluster Parameter Group та інстанси (use_aurora = true)
        │   ├── outputs.tf               # Виводи (db_endpoint, db_reader_endpoint, db_port, db_type тощо)
        │   ├── rds.tf                   # Стандартний інстанс aws_db_instance (use_aurora = false)
        │   ├── shared.tf                # Спільні ресурси: DB Subnet Group, Security Group, DB Parameter Group
        │   └── variables.tf             # Вхідні змінні з типами, описами та значеннями за замовчуванням
        ├── s3-backend/
        │   ├── dynamodb.tf              # Таблиця DynamoDB для блокування стану Terraform
        │   ├── outputs.tf
        │   ├── s3.tf                    # Версіонований та шифрований S3-бакет для Terraform state
        │   └── variables.tf
        └── vpc/
            ├── outputs.tf
            ├── routes.tf                # Таблиці маршрутизації, Internet Gateway та NAT Gateway
            ├── variables.tf
            └── vpc.tf                   # VPC (10.0.0.0/16), публічні та приватні підмережі
```

---

## 4. Обчислювальний кластер EKS та безпека мережі (`modules/eks`)

Worker Nodes кластера EKS розміщені у **приватних підмережах** (`module.vpc.private_subnet_ids`) із виходом в інтернет через NAT Gateway, тоді як зовнішні балансувальники навантаження (`LoadBalancer`) розгортаються у публічних підмережах завдяки тегам `kubernetes.io/role/elb = "1"`. Для стабільної роботи повного стеку сервісів у межах AWS Free Tier використовуються інстанси **`m7i-flex.large`** (2 vCPU, 8 ГБ RAM, ліміт до 29 подів на вузол):

```hcl
module "eks" {
  source         = "./modules/eks"
  cluster_name   = "lesson-8-eks"
  subnet_ids     = module.vpc.private_subnet_ids
  instance_types = ["m7i-flex.large"]
}
```

> **Чому `m7i-flex.large` та приватні підмережі:** інстанси `t3.medium` не входять до оновленого AWS Free Tier і мають обмеження до 17 подів на ноду, чого недостатньо для одночасного запуску системних подів EKS, моніторингу, Jenkins та Argo CD. Розміщення вузлів у приватних підмережах ізолює обчислювальний шар від прямого доступу з інтернету.

---

## 5. Універсальний модуль баз даних (`modules/rds`)

Модуль `modules/rds` інкапсулює створення керованої бази даних в AWS і дозволяє без дублювання коду розгортати як бюджетний однонодовий інстанс **Amazon RDS** (сумісний з AWS Free Tier), так і відмовостійкий кластер **Amazon Aurora**.

### 5.1. Реалізований функціонал
- **Умовна архітектура (`use_aurora`):**
  - При `use_aurora = false` створюється один інстанс `aws_db_instance` із шифруванням сховища `gp3` та автоскейлінгом диска (`allocated_storage` → `max_allocated_storage`).
  - При `use_aurora = true` створюється кластер `aws_rds_cluster`, кластерна група параметрів `aws_rds_cluster_parameter_group` та інстанси `aws_rds_cluster_instance` (1 `writer` при `multi_az = false`, або `writer` + `reader` при `multi_az = true`).
- **Спільні ресурси (`modules/rds/shared.tf`):**
  - `aws_db_subnet_group` — об'єднує приватні підмережі в різних зонах доступності (AZ).
  - `aws_security_group` — відкриває вхідний TCP-трафік лише на порт БД (`5432` для PostgreSQL або `3306` для MySQL) виключно для Security Group кластера EKS (`module.eks.cluster_security_group_id`).
  - `aws_db_parameter_group` — налаштовує базові параметри продуктивності та логування (`max_connections`, `log_statement`, `work_mem`).

### 5.2. Приклад використання модуля (`main.tf`)

```hcl
module "rds" {
  source = "./modules/rds"

  project_name = "django-app"
  environment  = "dev"
  use_aurora   = false

  vpc_id                     = module.vpc.vpc_id
  subnet_ids                 = module.vpc.private_subnet_ids
  allowed_cidr_blocks        = []
  allowed_security_group_ids = [module.eks.cluster_security_group_id]

  engine           = "postgres"
  engine_version   = "15"
  parameter_family = "postgres15"
  instance_class   = "db.t3.micro"
  multi_az         = false

  db_name         = "djangodb"
  master_username = "dbadmin"
  master_password = var.db_password

  db_parameters = {
    max_connections = "100"
    log_statement   = "all"
    work_mem        = "4096"
  }

  depends_on = [module.vpc, module.eks]
}
```

### 5.3. Як змінити тип БД, рушій (engine) або клас інстансу

| Сценарій розгортання | `use_aurora` | `engine` | `engine_version` | `parameter_family` | `instance_class` | `multi_az` |
|---|---|---|---|---|---|---|
| **RDS PostgreSQL (Free Tier / Dev)** | `false` | `"postgres"` | `"15"` | `"postgres15"` | `"db.t3.micro"` | `false` |
| **RDS PostgreSQL (Prod High Availability)** | `false` | `"postgres"` | `"15"` | `"postgres15"` | `"db.t3.small"` | `true` |
| **RDS MySQL** | `false` | `"mysql"` | `"8.0"` | `"mysql8.0"` | `"db.t3.micro"` | `false` |
| **Aurora PostgreSQL (Writer only)** | `true` | `"aurora-postgresql"` | `"15.4"` | `"aurora-postgresql15"` | `"db.t3.medium"` | `false` |
| **Aurora PostgreSQL (Writer + Reader)** | `true` | `"aurora-postgresql"` | `"15.4"` | `"aurora-postgresql15"` | `"db.r6g.large"` | `true` |
| **Aurora MySQL** | `true` | `"aurora-mysql"` | `"8.0.mysql_aurora.3.05.2"` | `"aurora-mysql8.0"` | `"db.t3.medium"` | `false` |

### 5.4. Опис усіх змінних модуля `modules/rds`

| Назва змінної | Тип | За замовчуванням | Опис |
|---|---|---|---|
| `project_name` | `string` | `"django-app"` | Назва проєкту, використовується як префікс імен ресурсів та у тегах |
| `environment` | `string` | `"dev"` | Середовище розгортання (`dev`, `staging`, `prod`) |
| `use_aurora` | `bool` | `false` | Режим роботи: `true` — створює Aurora Cluster, `false` — стандартний RDS інстанс |
| `vpc_id` | `string` | *(обов'язкова)* | ID VPC, у якій створюється Security Group для бази даних |
| `subnet_ids` | `list(string)` | *(обов'язкова)* | Список ID приватних підмереж (мінімум 2 у різних AZ) для DB Subnet Group |
| `allowed_cidr_blocks` | `list(string)` | `["10.0.0.0/16"]` | Список CIDR-блоків мережі, яким дозволено підключення до порту БД |
| `allowed_security_group_ids` | `list(string)` | `[]` | Список ID Security Groups (у `main.tf` передається `module.eks.cluster_security_group_id`) |
| `engine` | `string` | `"postgres"` | Рушій БД: `postgres`, `mysql` (для RDS) або `aurora-postgresql`, `aurora-mysql` (для Aurora) |
| `engine_version` | `string` | `"15"` | Версія обраного рушія бази даних |
| `parameter_family` | `string` | `"postgres15"` | Сімейство параметрів AWS DB Parameter Group |
| `instance_class` | `string` | `"db.t3.micro"` | Клас обчислювального інстансу БД (`db.t3.micro` для RDS; від `db.t3.medium` для Aurora) |
| `allocated_storage` | `number` | `20` | Початковий обсяг диска в ГБ (застосовується лише для стандартного RDS) |
| `max_allocated_storage` | `number` | `100` | Максимальний обсяг диска в ГБ для автоскейлінгу (лише для стандартного RDS) |
| `db_name` | `string` | `"djangodb"` | Назва початкової бази даних, що створюється при ініціалізації |
| `master_username` | `string` | `"dbadmin"` | Ім'я головного адміністратора бази даних |
| `master_password` | `string` | *(обов'язкова)* | Пароль адміністратора БД (мінімум 8 символів, позначений як `sensitive = true`) |
| `multi_az` | `bool` | `false` | Висока доступність: standby-репліка для RDS або додатковий reader-інстанс для Aurora |
| `backup_retention_period` | `number` | `0` | Термін зберігання автоматичних резервних копій у днях (`0` для сумісності з Free Tier) |
| `skip_final_snapshot` | `bool` | `true` | Пропускати створення фінального знімка при видаленні БД (`true` для dev/тестів) |
| `db_parameters` | `object` | `{100, "all", "4096"}` | Об'єкт базових параметрів БД: `max_connections`, `log_statement`, `work_mem` |

---

## 6. Інтеграція Django, ECR та Helm-чарту з AWS RDS

У Helm-чарті `final-project/charts/django-app/` та модулі `modules/argo_cd/` реалізовано автоматичну передачу всіх параметрів інфраструктури без зберігання секретів чи AWS Account ID у репозиторії:

- **Динамічний ECR URL:** Terraform передає `module.ecr.ecr_repository_url` у Jenkins (`ECR_REPOSITORY_URL` через JCasC) та у маніфест Argo CD `Application` (`image.repository`).
- **Автоматична передача облікових даних RDS:** модуль `argo_cd` створює `kubernetes_secret.django_db_credentials` у namespace `default` зі змінними `POSTGRES_PASSWORD` (із `var.db_password`) та `SECRET_KEY` (генерується через `random_password`), а також передає актуальний `module.rds.db_endpoint` через `helm.parameters`.
- **Production-налаштування контейнера:** застосунок запускається через **Gunicorn** (`gunicorn config.wsgi:application --bind 0.0.0.0:8000 --workers 2`), у `values.yaml` встановлено `DEBUG: False`, а в `deployment.yaml` налаштовані `livenessProbe` та `readinessProbe`.

---

## 7. Моніторинг (Prometheus & Grafana — `modules/monitoring`)

Модуль `modules/monitoring` розгортає стек **`kube-prometheus-stack`** у namespace `monitoring`, забезпечуючи повну спостережуваність за кластером та застосунком:

- **Компоненти стеку:** Prometheus Operator, Prometheus Server, Alertmanager, Grafana, Node Exporter та `kube-state-metrics`.
- **Ключові дашборди у Grafana:**
  - *Kubernetes / Compute Resources / Cluster* — загальна утилізація CPU, пам'яті та мережі по всіх неймспейсах (`default`, `argocd`, `jenkins`, `monitoring`).
  - *Kubernetes / Compute Resources / Namespace (Pods)* — детальні метрики подів застосунку `django-app` у реальному часі.
  - *Kubernetes / Compute Resources / Node (Pods)* — розподіл навантаження між нодами `m7i-flex.large`.

---

## 8. Інструкція із запуску, доступу до UI та очищення

### 8.1. Попередні вимоги та змінні середовища
Переконайтеся, що встановлені `terraform >= 1.5.0`, `aws-cli`, `kubectl` та `helm`. Задайте чутливі змінні перед запуском Terraform:

```bash
export TF_VAR_github_token="<YOUR_GITHUB_PAT>"
export TF_VAR_db_password="<YOUR_SECURE_DB_PASSWORD>"
```

### 8.2. Етап 1 — Bootstrap віддаленого сховища стану (S3 + DynamoDB)
Перед першим розгортанням основної інфраструктури створіть S3-бакет та таблицю DynamoDB для збереження Terraform state:

```bash
cd final-project
terraform -chdir=bootstrap init
terraform -chdir=bootstrap apply -auto-approve
```

### 8.3. Етап 2 — Розгортання основної інфраструктури

```bash
terraform init
terraform fmt -recursive
terraform validate
terraform apply -auto-approve
```

### 8.4. Підключення `kubectl`, перевірка ресурсів та отримання паролів

```bash
aws eks update-kubeconfig --region us-west-2 --name lesson-8-eks
kubectl get nodes -o wide
kubectl get all -n jenkins
kubectl get all -n argocd
kubectl get all -n monitoring
kubectl get hpa -n default

# Пароль адміністратора Argo CD (логін: admin)
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d; echo ""

# Пароль адміністратора Jenkins (логін: admin)
kubectl -n jenkins get secret jenkins -o jsonpath="{.data.jenkins-admin-password}" | base64 -d; echo ""

# Пароль адміністратора Grafana (логін: admin)
kubectl -n monitoring get secret grafana -o jsonpath="{.data.admin-password}" | base64 -d; echo ""
```

### 8.5. Доступ до веб-інтерфейсів
Доступ до всіх сервісів можливий як через `kubectl port-forward`, так і через зовнішні AWS `LoadBalancer` URL (`kubectl get svc -A`):

- **Jenkins:**
  ```bash
  kubectl port-forward svc/jenkins 8080:8080 -n jenkins
  ```
  Відкрити `http://localhost:8080` та запустити пайплайн `django-app-ci` для збірки й публікації образу в ECR.
- **Argo CD:**
  ```bash
  kubectl port-forward svc/argocd-server 8081:443 -n argocd
  ```
  Відкрити `https://localhost:8081` (прийняти самопідписаний сертифікат у браузері).
- **Grafana:**
  ```bash
  kubectl port-forward svc/grafana 3000:80 -n monitoring
  ```
  Відкрити `http://localhost:3000` для перевірки метрик кластера та подів `django-app`.

### 8.6. Коректне видалення ресурсів (Cleanup)
Щоб уникнути непередбачуваних витрат в AWS після завершення перевірки, видаліть спочатку основну інфраструктуру, а потім — bootstrap-ресурси S3/DynamoDB:

```bash
# 1. Видалення балансувальників навантаження, створених контролером EKS (за потреби)
for lb in $(aws elb describe-load-balancers --region us-west-2 --query "LoadBalancerDescriptions[].LoadBalancerName" --output text); do
  aws elb delete-load-balancer --region us-west-2 --load-balancer-name "$lb"
done

# 2. Повне видалення основної інфраструктури (EKS, RDS, VPC, ECR)
terraform destroy -auto-approve

# 3. Видалення S3-бакета та таблиці DynamoDB для Terraform state
terraform -chdir=bootstrap destroy -auto-approve
```