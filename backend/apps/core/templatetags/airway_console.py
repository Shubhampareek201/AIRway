"""Build navigation from Django's permission-filtered app list, never a second registry."""
from urllib.parse import urlencode

from django import template
from django.contrib import admin
from django.urls import reverse

register = template.Library()

# A new model automatically appears in its app's group. Third-party apps
# stay reachable in System even when they have no AIRway-specific label.
SECTIONS = {
    "visits": ("Bookings", "calendar_month"),
    "people": ("People", "group"),
    "catalog": ("Services & offers", "storefront"),
    "money": ("Money", "account_balance_wallet"),
    "help": ("Support & reviews", "forum"),
    "coverage": ("Locations & dispatch", "map"),
    "system": ("System", "tune"),
}
APP_SECTIONS = {
    "bookings": "visits", "accounts": "people", "workers": "people",
    "catalog": "catalog", "payments": "money", "finance": "money",
    "wallet": "money", "ratings": "help", "notifications": "help",
}
EXCEPTIONS = {
    "core.city": "coverage", "core.zone": "coverage", "catalog.cityservice": "coverage",
    "bookings.dispatchconfiguration": "coverage", "accounts.devicetoken": "system",
    "accounts.consentlog": "system", "accounts.supportticket": "help",
    "accounts.accountdeletionrequest": "help", "bookings.bookingdispute": "help",
    "bookings.bookingreworkproposal": "help", "bookings.bookingstartotpexception": "help",
    "bookings.customercampaign": "catalog", "bookings.campaignredemption": "catalog",
    "bookings.bookingvariablecost": "money", "bookings.bookingfinancereconciliation": "money",
    "workers.workerearning": "money", "workers.workerwithdrawalrequest": "money",
    "workers.workerpayoutsettlement": "money", "workers.workerrewardwallet": "money",
    "workers.workerrewardtransaction": "money", "workers.workerrewardwithdrawal": "money",
}
SHORTCUTS = {
    "bookings.booking": ("Bookings", "calendar_month", "Visits and service progress"),
    "bookings.order": ("Orders", "receipt_long", "Items, totals and cash reviews"),
    "workers.workerprofile": ("Workers", "engineering", "Profiles and availability"),
    "catalog.service": ("Services", "home_repair_service", "Prices, variants and tasks"),
    "payments.payment": ("Payments", "payments", "Advances and balances"),
    "payments.paymentrefund": ("Refunds", "currency_exchange", "Refund status and history"),
    "accounts.user": ("User accounts", "group", "Customers, workers and staff"),
    "core.zone": ("Service areas", "map", "Coverage and map boundaries"),
}
LABELS = {
    "accounts.supportticket": "Customer enquiries", "bookings.bookingdispute": "Disputes",
    "payments.refundfinancereview": "Refund reviews", "workers.workerwithdrawalrequest": "Payout requests",
    "catalog.cityservice": "Services by city", "bookings.customercampaign": "Offers",
    "bookings.bookingfollowup": "Booking follow-ups", "workers.workerschedule": "Working hours",
}
QUEUES = (
    ("workers.workerprofile", "Worker applications", "person_add", "status", "pending"),
    ("workers.worklocationrequest", "Work location changes", "pin_drop", "status", "pending"),
    ("accounts.supportticket", "Open enquiries", "chat_bubble", "status", "open"),
    ("bookings.bookingdispute", "Open disputes", "flag", "status", "open"),
    ("bookings.bookingfollowup", "Follow-ups to review", "event_repeat", "state", "review"),
    ("workers.workerwithdrawalrequest", "Pending payouts", "account_balance", "status", "pending"),
    ("payments.refundfinancereview", "Open refund reviews", "currency_exchange", "status", "open"),
)


def links_for(app_list, path):
    for app in app_list:
        label = app["app_label"]
        for item in app["models"]:
            url = item.get("admin_url") or item.get("add_url")
            if not url:
                continue
            key = f'{label}.{item["object_name"].lower()}'
            name = str(item["name"])
            title = SHORTCUTS[key][0] if key in SHORTCUTS else LABELS.get(key, name)
            yield key, {
                "title": title, "url": url, "add_url": item.get("add_url"),
                "active": path.startswith(url), "keywords": f'{app["name"]} {name}',
                "section": EXCEPTIONS.get(key, APP_SECTIONS.get(label, "system")),
                "item": item,
            }


@register.simple_tag(takes_context=True)
def console_sections(context):
    request = context["request"]
    groups = {key: [] for key in SECTIONS}
    for key, link in links_for(context.get("available_apps", []), request.path):
        groups[link["section"]].append(link)
    return [
        {"name": title, "icon": icon, "links": sorted(groups[key], key=lambda row: row["title"]),
         "active": any(link["active"] for link in groups[key])}
        for key, (title, icon) in SECTIONS.items() if groups[key]
    ]


@register.simple_tag(takes_context=True)
def console_home(context):
    request = context["request"]
    links = dict(links_for(context["app_list"], request.path))
    shortcuts = [
        {"title": title, "hint": hint, "icon": icon, "url": links[key]["url"]}
        for key, (title, icon, hint) in SHORTCUTS.items() if key in links
    ]
    queue = []
    for key, title, icon, field, value in QUEUES:
        if key not in links:
            continue
        item = links[key]["item"]
        if not item.get("admin_url") or not (item["perms"].get("view") or item["perms"].get("change")):
            continue
        # Use the same row restrictions and filter as the linked changelist.
        model_admin = admin.site.get_model_admin(item["model"])
        count = model_admin.get_queryset(request).filter(**{field: value}).count()
        url = item["admin_url"] + "?" + urlencode({field + "__exact": value})
        if key == "workers.workerprofile" and request.user.is_superuser:
            url = reverse("admin_dashboard:applications") + "?status=pending"
        queue.append({"title": title, "url": url, "icon": icon, "count": count})
    payments = links.get("payments.payment", {}).get("item")
    if (payments and payments.get("admin_url")
            and (payments["perms"].get("view") or payments["perms"].get("change"))):
        from apps.payments.recovery import gateway_queue
        rows = admin.site.get_model_admin(payments["model"]).get_queryset(request)
        for mode, title, icon in (
            ("review", "Payments needing review", "fact_check"),
            ("waiting", "Awaiting gateway confirmation", "hourglass_top"),
        ):
            queue.append({
                "title": title, "icon": icon, "count": gateway_queue(rows, mode).count(),
                "url": payments["admin_url"] + "?" + urlencode({"gateway_check": mode}),
            })
    queue.sort(key=lambda row: -row["count"])
    return {"queue": queue, "shortcuts": shortcuts, "total": sum(row["count"] for row in queue)}


@register.simple_tag(takes_context=True)
def console_app(context):
    return [link for _, link in links_for(context["app_list"], context["request"].path)]
