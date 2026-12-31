# AIRway business rules audit

28 December 2026 · Customer checkout, fulfilment, collections and payouts · Local demo

Reviewed source at `4c48d5ce` and the changes accompanying this note. The owner confirmed that each appointment unlocks independently. The [payment policy](PAYMENT_AND_SETTLEMENT_POLICY.md), [dispatch requirements](../booking/BOOKING_DISPATCH_PRD.md) and [service requirements](AIRWAY_SERVICE_BOOKING_REQUIREMENTS.md) are the starting points. Live database values, individual orders, real devices, background jobs, external credentials and bank settlements were outside this source review. Regression cases were written and left unexecuted at the owner's request.

## What the customer should see

For two ordinary appointments of ₹1,000 and ₹500 after discounts and tax, a 30% configuration collects ₹450 online before dispatch. The advance allocation is ₹300 and ₹150. Completing the first appointment by OTP unlocks ₹700. Using ₹200 wallet credit leaves ₹500 online. The other ₹350 stays locked until the second appointment's own completion. If the second appointment is cancelled instead, its refundable advance starts at ₹150 before any applicable retained fee or previous refunds. It cannot refund the first appointment. The figures illustrate arithmetic only.

| Area | Finding and change | Evidence in the repository |
| --- | --- | --- |
| Prices and offers | The preview and checkout calculate service subtotals, allocated offer discounts and tax on discounted lines. Campaign rules check eligibility, stacking, budget and the contribution floor. Budget is reserved, redeemed after payment or released for an abandoned order. No new rate, fee or coupon was introduced. | `bookings/campaigns.py`, `bookings/views.py`, `catalog/finance.py` |
| Advance and assignment | The default advance is 30%. Dispatch checks payment and allocation. Eligible workers depend on approval, zone, schedule, online state and capability. Existing prepaid plan and legacy paths stay separate. The API now stops expired holds and timed-out attempts before a new charge, even between cleanup cycles. Late captures still go through reconciliation. | `bookings/dispatcher.py`, `workers/eligibility.py`, `bookings/tasks.py`, `payments/stage_rules.py` |
| Completion and balances | An ordinary completed status alone could open payment. Reads, payment creation and capture now require recorded OTP verification. The completion notice uses the current appointment's due amount. The other appointment can remain unfinished. Generic edits and deletion on the customer booking endpoint are disabled. | `bookings/views.py`, `payments/customer_money.py`, `payments/views.py`, `payments/verify_view.py` |
| Inspections and extras | Quote approval can unlock repair payment before service. The screen now credits the paid service allocation instead of assuming the whole visit price was paid. A stale quote ID or credit is rejected on review. Exact coverage avoids requesting a zero-value payment. Below-credit estimates and refunded advances need review. Customer estimates omit internal worker payouts. Approved extras follow their recorded payment choice. | `bookings/serializers.py`, `bookings/extra_work.py`, `payments/stage_rules.py`, `workers/views.py`, `workers/earnings.py` |
| Customer wallet | Only a balance can consume wallet credit. The customer cannot cash it out. Existing reserve, capture and release records support retries. The top-up confirmation path checks the provider transaction, amount, currency and capture state. Customer credits and worker withdrawals are separate. | `wallet/services.py`, `wallet/views.py`, `payment_api.dart`, `wallet_policy.dart` |
| Cash | Previously the worker alone could settle the appointment. Reporting now creates a pending receipt on the locked order. The customer must separately confirm the amount. Pending review blocks an online or wallet payment for that same balance. A decline keeps it unpaid. A repeated confirmation returns the original result. Cash still needs remittance or an offset against earnings. | `payments/cash_receipts.py`, `payments/verify_view.py`, `finance/services.py`, `assigned_job_screen.dart`, `customer_order_screen.dart` |
| Cancellation | The previous refund callback checked its execution time. New bookings retain their displayed policy. Estimation and refund processing share the fee window, using the recorded cancellation time for the actual charge. A stale estimate is rejected before cancellation. The default window is zero hours and no charge was enabled. Older bookings without a policy snapshot use the configured fallback. | `bookings/cancellation.py`, `payments/refunds.py`, `customer_cart_screen.dart` |
| Refunds and disputes | Customer and platform cancellations have separate reasons. Refunds track the affected line and funded components. Existing worker payout or COD history may require finance review. Rework requires a customer decision and has a distinct worker earning. Recurring plans have unused-visit accounting. No extra penalty was added. | `payments/refunds.py`, `bookings/disputes.py`, `bookings/admin.py`, `bookings/recurring.py` |
| Referrals | A qualifying customer service must exceed ₹500 before tax and offers. The eligible referrer receives ₹200 and the new customer ₹100 promotional credit once. Profile and terms copy now include the threshold. Worker missions and worker referrals use separate rules. | `accounts/referrals.py`, `workers/missions.py`, `customer_home_screen.dart`, `legal_documents_screen.dart` |
| Worker and platform accounts | Captures post to customer funds held. Gateway amounts and worker-held cash have different accounts. Fixed payout snapshots take precedence, with commission rules on legacy paths. Earnings, offsets, recoveries, settlements and withdrawals have distinct records. No payout or commission setting was changed. | `workers/earnings.py`, `finance/services.py`, `finance/admin.py` |
| Admin controls | Orders are read-only in the general admin form. Cash reviews are visible there. Use dedicated actions for changes. Manual wallet postings now need active staff with `wallet.add_wallettransaction` or superuser access. Manual credits require a reference and description. A repeated identical credit is idempotent per wallet, conflicting reuse is rejected. Admin log records the actor, reason, reference and balances. | `bookings/admin.py`, `payments/admin.py`, `wallet/views.py` |
| Customer records | Payments and refunds are searchable by service, order number and offer. Enter an exact order like #123. Cash awaiting confirmation, expired holds, refunds under review, due now and due later are distinct. The customer document remains an Order Statement. | `payment_options_screen.dart`, `order_money_panel.dart`, `order_statement.dart`, `booking_list_screen.dart` |

Backend paths in the table are relative to `backend/apps/`. Flutter files live under `app/lib/features/`.

## Remaining risks before real payments

1. Some Razorpay order creation and late-capture reversal calls still occur inside transactions in `payments/views.py` and `payments/verify_view.py`. Move those calls behind durable, idempotent provider attempts with reconciliation for unknown outcomes. Verify concurrent retries, lock ordering and recovery on PostgreSQL before real collection.
2. Standard service and appointment cancellations now store a follow-up in the same transaction. Review cancellations predating this migration, legacy allocations and recurring plan callbacks separately. Reconcile uncertain provider refunds against their original references before any adjustment.
3. Cart and older standalone inspection paths can collect different initial amounts. The displayed credit now follows the captured allocation. Review actual catalogue examples and approve any change to those initial prices separately. For a quote below the paid credit, finance must resolve the difference before approval.
4. Check historical completed services missing OTP evidence and legacy wallet attempts. Keep them under review instead of manufacturing verification. The cash review flow cannot establish physical receipt or bank settlement. Reconcile exceptions, competing reports and remittance history with a finance operator.
5. Confirm live prices, tax configuration, gateway access, production cash policy, worker payout accounts and document wording before launch. No live rates or credentials were installed.

## Verification queue

- Use the existing customer and two professionals. Check both appointment orders, another worker's access, cancellation of one line and group, completion with an expired or reused code, and duplicate checkout after a timeout.
- Review a discounted cart and paise rounding. Check wallet-only and combined final balances, released holds, duplicate callbacks, an app close after capture and an expired checkout with a late capture.
- Check cash report, duplicate tap, decline, corrected report, wrong customer and amount, concurrent online payment, approval replay, finance journal, worker remittance and payout offsets.
- Change the configured fee after checkout. Cross the fee boundary with the dialog open. Reconcile partial refunds, source splits, no-show, provider failure and finance holds.
- Review inspection credit, revised quotes, additional work, worker payout privacy, cancellation, disputes and prepaid visits. Check the two referral thresholds of ₹500 and ₹500.01.
- On a small Android screen in both languages, check search, empty filters, cash review, pending refunds and the shared Order Statement. Check the staff permission and audit log on a separate account.

## Booking recovery

Apply migrations through bookings 0043 and payments 0019 before using the updated server. Existing accounts and orders stay in place. Follow-ups begin with new cancellations and ongoing dispatch. The migration does not initiate historical refunds.

| Event | Customer and worker experience | Operator action |
| --- | --- | --- |
| Checkout closed, no confirmation | Check payment reads the recorded online attempt. A matching captured amount follows the normal settlement path. Only that stage, appointment or separate extra is paused during verification. | Filter Payments by Gateway check. An inconsistent or already reversed capture needs review. No live lookup is made with the default dummy settings. |
| Provider unavailable or still processing | The amount is shown separately from payments due. The timeout job preserves the pending attempt and its wallet hold. | Restore gateway connectivity. Pending attempts are checked again on the next eligible pass. A failed attempt can be checked from the order. |
| Same-day and next-day visits within 24 hours | Offer available slots at regular prices. A scheduled service is confirmed on acceptance. | Keep the normal advance and balance split. No urgency surcharge or guaranteed response time. |
| Paid visit, still unassigned | Send one notice per appointment 24 hours before the slot, including when no worker was eligible. For matching started within 24 hours, allow up to two hours or half the remaining time, whichever is shorter. The customer can reschedule for free, cancel for the remaining advance without a fee, or keep waiting. | Keep the original deadline and fee waiver when the customer waits. A new slot starts a new matching cycle. Worker reminders remain private. |
| Slot passes without assignment | Expire the visit and queue a refund to the original payment method for its captured advance, less any prior refunds. Keep other appointments intact. | Review assigned no-shows, work evidence, disputes and missed prepaid plan visits separately. |
| Online refund tracking | The bill lists the amount, reference and an estimated bank credit window once available. Only the customer can mark receipt after processing. | A customer acknowledgement is separate from bank confirmation. It never moves money or changes the ledger. Review uncertain or failed refunds before retrying. |
| Cancellation callback missed | The order shows a pending check until eligibility is established. Submitted refunds continue in the payment history. | A recovery pass picks up unprocessed work and claims abandoned for ten minutes. After three execution errors the case needs review. A provider timeout or a finance hold requires review immediately. |
| Worker sees a completed appointment | The job refreshes payment status. Online attempts, reported cash and settled balances suppress a new cash report. | Review the payment and cash receipt before resolving discrepancies. Completion alone does not confirm collection. |

### Local setup

Run these from the repository root in PowerShell after pulling the branch.

```powershell
cd backend
..\.venv\Scripts\python.exe manage.py migrate
```

Use the normal Celery worker and Beat for scheduled processing. For a local setup with only Django running, open another backend terminal and run the command below. Use a single scheduler.

```powershell
..\.venv\Scripts\python.exe manage.py recover_bookings --watch
```

Omit `--watch` for a single pass. This command applies real database changes, including expiry of unpaid holds, worker offers and refund processing. It uses the configured provider. Keep the demo environment isolated from live credentials. Stop the local loop with Ctrl+C. This command covers booking recovery and does not replace unrelated recurring jobs.

### Verification still required

Use a sandbox checkout and PostgreSQL with concurrent requests. Close the app after capture, delay the webhook, lose connectivity, then replay the callback. Check the ledger, wallet reservation, appointment balance and dispatched offers. Also check a missed appointment, help requested twice, partial cancellation, a provider refund timeout followed by a signed success, a worker finance hold, and an offline worker returning to a settled job.

## Service pricing review

Show the service fee or fixed price before selection. Review quantity, offer savings, applicable service-level tax, total, online advance and remaining amount before payment. Preserve accepted amounts, adjustments and refund references in the order record. The current Order Statement is a receipt for reference only.

Use the catalog contribution calculation before enabling each service or coupon. Start with pre-tax revenue and subtract worker payout, gateway fees, variable costs and reserves for promotions, rewards, rework and refunds. Check the margin and minimum contribution against both standard and discounted bookings. Avoid counting a discount in both realized revenue and reserve. Compare estimates with actual settled orders by service and locality. Contribution still has to cover overhead.

Keep test rates in the demo. Before enabling real collections, confirm registration, the supplier and operator obligations for each service with a tax professional. Configure applicable rates and document type only after verification.

## Same-visit changes

A worker can propose up to 20 related services on an active visit. The item prices are quoted before tax. The booking service supplies the tax rate and its payout basis applies to the extra subtotal. Extra minutes alone do not increase the bill. Use a separate appointment for unrelated trades or different tax treatment.

The customer can decline or approve the itemized price. The worker can withdraw only an undecided proposal. Leave the original advance intact. Collect separately online before completion, or add the full extra to an open appointment balance payable after the completion code. Paid or inspection visits only offer separate payment. Do not modify the scope while a completion code is active. Expired, declined and withdrawn proposals add nothing.
