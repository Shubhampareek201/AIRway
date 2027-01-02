# Remaining market operations

This change is additive to the 30% advance / 70% final payment lifecycle. It is
not an instruction to run tests, make live payouts or automatically enable optional
policies.

- Gateway creation and reversal claims persist exact references; ambiguous network
  responses are held for reconciliation, never blindly submitted twice.
- Emergency replacement requests are scoped to the affected appointment group.
  Operations approves only verified, unstarted appointments; finance/evidence/
  legacy order-wide conflicts are held for manual recovery. The former worker
  is excluded from the replacement dispatch. Unaffected appointments stay intact.
- Customers can opt into a one-time 30/60/90-day repeat reminder. Reminders do not
  automatically create bookings or charges.
- Optional per-service training requirements default off; staff verify and revoke
  certificates. Worker performance shows a transparent rolling score only after
  minimum sample thresholds. Score does not alter existing ranking or earnings.
- Worker protection opens a finance review for eligible overdue balance collections.
  Monthly protection budget defaults to zero. Finance approves individual cases.
  Funded earnings are never paid twice; affected final balances use online settlement
  instead of COD so cash cannot be allocated a second time. Ordinary COD is unchanged.
- RazorpayX live verification and payouts default off. Finance provisions a bank
  beneficiary in the provider dashboard linked to the worker reference
  airway-worker-<id>, submits the validation and fund-account IDs, and an independent
  reviewer matches the holder and masked bank details. After configuration, Finance
  drafts earnings/reward/weekly transfers and a second reviewer approves. Only
  verified processed transfers with a UTR are recorded as paid. An ambiguous
  submission is held: an authorized operations administrator can reconcile an
  exact provider payout ID using the reconcile_live_payout management command
  without creating another transfer. Provider reversals require finance review.
  Production integration, credentials and account funding are external prerequisites.
- A separate production container template, health endpoints and Celery heartbeat
  are provided in deploy/production. Existing pilot remains separate.

Schema changes are supplied as migrations; execution and runtime regression checks
are deferred under the project's no-test/no-execution instruction.
