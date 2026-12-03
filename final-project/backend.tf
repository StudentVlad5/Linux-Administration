terraform {
  backend "s3" {
    bucket         = "vlad-popov-final-project-state-us-west-2"
    key            = "final-project/terraform.tfstate"
    region         = "us-west-2"
    dynamodb_table = "terraform-locks-final-project"
    encrypt        = true
  }
}
