"""Public Play listing links. No login, account lookup, analytics or form tracking."""
from django.conf import settings
from django.core.exceptions import ValidationError
from django.core.validators import validate_email
from django.shortcuts import render
from django.views.decorators.http import require_safe


def policy_details():
    email = getattr(settings, "AIRWAY_SUPPORT_EMAIL", "")
    try:
        validate_email(email)
    except ValidationError:
        email = ""
    fields = {
        "contact": email,
        "operator": getattr(settings, "AIRWAY_OPERATOR", ""),
        "address": getattr(settings, "AIRWAY_OPERATOR_ADDRESS", ""),
        "retention": getattr(settings, "AIRWAY_RETENTION_NOTICE", ""),
    }
    fields["approved"] = all(fields.values()) and getattr(settings, "AIRWAY_POLICY_APPROVED", False)
    return fields


@require_safe
def policy_page(request, deletion=False):
    return render(request, "airway_policy.html", {**policy_details(), "deletion": deletion})
