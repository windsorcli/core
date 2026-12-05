---
title: Backup bucket
description: Off-cluster object storage buckets for backups, with a credential scoped to each bucket.
stack_name: Backup bucket
stack_backing: AWS S3, Cloudflare R2, Backblaze B2
---

# Backup bucket

The backup-bucket category has one module per provider: `aws`, `cloudflare`,
and `backblaze`. Each creates a private bucket, an expiry rule for old
objects, and a credential that can read and write only that bucket.

All three modules output the same five values: `endpoint`, `region`,
`bucket`, `access_key_id`, and `secret_access_key`. Any S3-compatible client
can use them. The stack only runs when `backup.bucket.driver` is set.

<!-- BEGIN_TERRAFORM_MODULES -->

## Modules

- [aws](aws/) — S3 bucket with an expiry rule and an IAM user scoped to the bucket.
- [backblaze](backblaze/) — B2 bucket with an expiry rule and an application key scoped to the bucket.
- [cloudflare](cloudflare/) — R2 bucket with an expiry rule and an account token scoped to the bucket.
<!-- END_TERRAFORM_MODULES -->
