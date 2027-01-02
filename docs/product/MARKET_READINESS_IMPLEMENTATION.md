# Market-readiness follow-ups — 30/70 lifecycle

These changes preserve the existing advance/balance percentages, service pricing,
wallet credit amounts, cancellations, quote acceptance, COD acknowledgement, and
worker earning/payout ledger. They add operations and guardrails around those
flows. No historical rewards are automatically backfilled and no refund causes an
automatic wallet debit. Review the existing finance, release and deployment
runbooks before activating optional controls.

## New behavior

- New single-service and cart reservations use the eligible worker pool across
  services and overlapping appointments; cart group validation rolls back on
  conflict. This is a conservative capacity estimate, not a named-worker promise.
  Existing reschedule/recurring booking rules still use their existing slot checks.
- Staged and separately paid extra-work gateway orders persist unique creation
  claims before network I/O. Ambiguous results retain the payment/wallet hold.
  Finance can see the receipt in Payments and independently locate it in the
  correct Razorpay account. The reconcile_gateway_order_creation management
  command accepts a local payment ID and independently verified gateway order ID;
  attachment does not mark the order paid. Never create a duplicate attempt to
  clear a claim. Standalone legacy payment and late-capture refund paths retain
  their existing implementation.
- Completion rewards require OTP, verified final settlement, and no active
  dispute/refund; COD must be remitted/reconciled. Later refunds are queued for
  staff review, not automatically clawed back. The existing reward eligibility
  values and wallet transaction keys are retained.
- Completed, undisputed, payable appointment balances generate a customer reminder
  after 24 hours, and staff review after 72 hours. Payments under review and
  unconfirmed cash receipts do not trigger collection restrictions. Existing
  worker earning hold/reconciliation remains authoritative.
- Upcoming assigned appointments send 24-hour and 2-hour reminders to both sides.
  Customers may opt into a one-time availability alert for an unavailable slot
  (no reservation, charge or guarantee). Repeat booking uses current prices and
  can request the same eligible professional for a short initial preference window.
- Staff can publish service-specific inclusions, exclusions and warranty terms
  in Service Quality Policies. New bookings snapshot those terms. A published
  service-quality warranty can extend the existing 7-day customer dispute period.
  No warranty is implied for an unconfigured service. Staff can require existing
  verified worker capabilities for task-neutral packages. Safety reports from
  assigned appointments are accepted before start; unresolved complaints enter a
  staff escalation queue. No automatic refund or promise of resolution is made.
- Finance can optionally submit and independently approve a masked external bank
  verification record. Different authorized staff must submit and approve; pending
  payouts and stale bank versions prohibit destination changes. This is not a live
  bank verification API and does not initiate actual bank transfers.

## Configuration and deployment

- AIRWAY_WORKER_SLOT_CAPACITY (default true): worker pool matching for new checkout.
- AIRWAY_OVERDUE_BOOKING_BLOCK_HOURS (default 0): disabled; choose a reviewed policy
  before enabling new-booking restrictions.
- AIRWAY_TRAVEL_SPEED_KMH (default 0): disabled; optionally estimate extra
  point-to-point travel time using AIRWAY_TRAVEL_ROUTE_FACTOR (default 1.4). It
  is not live traffic or precise route planning.
- AIRWAY_COMPLAINT_REVIEW_HOURS (default 24): staff escalation threshold, not a
  contractual guarantee.
- AIRWAY_MANUAL_BANK_VERIFICATION (default false): disabled in the pilot. Only
  enable after establishing a real external beneficiary-verification process
  and authorized finance reviewers. Existing live-release checks remain enforced.
- Review and apply the included Django migrations through the approved deployment
  procedure. Keep the Celery worker and beat running in production; the existing
  periodic pilot command also processes these queues. Configure real push,
  payment, monitoring, backup/restore and finance/support operations separately.
- The Flutter source changed; the packaged pilot web artifact was not rebuilt.
  Verify on a staging environment when the owner approves validation.

## Remaining release work

Live bank/payout integration and production infrastructure, full durable handling
of legacy payment creation and late-capture refunds, emergency reassignment of
already accepted jobs with correct financial ownership, structured training/
certification and performance dashboards, customer-opted recurring service
marketing reminders, and a staffed worker payment-protection policy remain
separate work. Existing no-show, safety, materials/tool list, skills, rating and
financial reconciliation paths remain in place.

This change was reviewed statically only at the owner's request. No tests, builds,
migrations or deployment commands were executed.
