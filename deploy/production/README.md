# Production deployment (operator checklist)

This is an opt-in deployment template, not a live deployment. The existing pilot,
30/70 payment policy and Render configuration are unchanged. Do not start the
stack until the release owner has approved the settings, provider connections
and database migrations. No tests or release commands are run by this change.

- Provision managed PostgreSQL and Redis (separate broker, result and API-cache
  locations), private network/TLS, backups and a restore plan. Use a paid
  always-on host with a public DNS name, HTTPS and static provider egress.
- Copy the environment example outside source control, set secrets, policy and
  operator details, and install the private Firebase credential and DB CA files
  under the ignored secrets directory. Only UID 10001 should be able to read the
  private credential. Do not copy secret files into the Docker build context.
- Review the entire app's public media namespace. Keep identity documents and
  evidence on the separate private upload volume. Back up database and both media
  volumes encrypted to private off-host storage, with retention/access controls;
  perform a controlled restore rehearsal before public launch.
- Use `docker compose --env-file production.env` for Compose operations. After approval, build the images, take a database backup, run the one-off
  release service (migrations + static collection), then start proxy, web,
  worker and exactly one beat scheduler. Do not scale beat. Use external HTTPS
  monitors for /healthz/, /readyz/ and /queue-healthz/; alert on 503s, queue lag,
  payment review backlog, refund holds, payout review and unavailable workers.
- Use separately approved Razorpay payment and RazorpayX credentials. Configure
  signed payment webhooks, provider account onboarding, production egress
  allowlisting and funding outside the repository. Keep live payouts disabled
  until Finance confirms the provider workflow and separate reviewers.
- Roll back application images only when compatible with the migrated schema;
  never drop financial history or blindly reverse payout records.

The template does not provision cloud resources, approve policy, create accounts,
configure real secrets, migrate data or perform verification of a real payment.
