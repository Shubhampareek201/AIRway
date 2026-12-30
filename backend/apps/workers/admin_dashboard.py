from django.contrib import admin, messages
from django.contrib.auth import authenticate, login, logout
from django.contrib.auth.decorators import user_passes_test
from django.core.paginator import Paginator
from django.db.models import Count, Q
from django.shortcuts import get_object_or_404, redirect, render
from django.urls import reverse
from django.views.decorators.http import require_POST

from .approval import APPROVAL_REQUIREMENTS, approve_worker, get_approval_requirements
from .models import WorkerDocument, WorkerProfile, WorkerService


def _is_super_admin(user):
    return user.is_authenticated and user.is_active and user.is_staff and user.is_superuser


super_admin_required = user_passes_test(
    _is_super_admin,
    login_url="admin_dashboard:login",
)


def admin_login(request):
    if _is_super_admin(request.user):
        return redirect("admin_dashboard:dashboard")

    error = ""
    if request.method == "POST":
        phone = request.POST.get("phone", "").strip()
        password = request.POST.get("password", "")
        user = authenticate(request, phone=phone, password=password)
        if user is not None and _is_super_admin(user):
            login(request, user)
            return redirect("admin_dashboard:dashboard")
        error = "Phone number or password is incorrect, or this account is not the Super Admin."

    return render(request, "workers/admin_dashboard/login.html", {"error": error})


@require_POST
@super_admin_required
def admin_logout(request):
    logout(request)
    return redirect("admin_dashboard:login")


def _workspace(request, page, title, **data):
    # Use exactly the same navigation, alerts, theme and search as /admin/.
    return render(request, f"workers/admin_dashboard/{page}.html", {
        **admin.site.each_context(request), "title": title, "active_page": page, **data,
    })


def _filters(request):
    status = request.GET.get("status", "pending")
    if status not in {"all", *WorkerProfile.Status.values}:
        status = "pending"
    return status, request.GET.get("q", "").strip()


@super_admin_required
def dashboard(request):
    counts = WorkerProfile.objects.aggregate(
        total=Count("pk"),
        **{
            value: Count("pk", filter=Q(status=value))
            for value in WorkerProfile.Status.values
        },
    )
    workers = WorkerProfile.objects.select_related("user").prefetch_related("worker_services__service")
    if counts["pending"]:
        workers = workers.filter(status=WorkerProfile.Status.PENDING).order_by("created_at", "pk")
    else:
        workers = workers.order_by("-created_at", "-pk")
    return _workspace(
        request, "dashboard", "Worker review", counts=counts, workers=workers[:6],
        status_filter="pending" if counts["pending"] else "all",
    )


@super_admin_required
def applications(request):
    status_filter, query = _filters(request)
    queryset = WorkerProfile.objects.select_related("user").prefetch_related("worker_services__service")
    if status_filter != "all":
        queryset = queryset.filter(status=status_filter)
    if query:
        queryset = queryset.filter(
            Q(user__name__icontains=query)
            | Q(user__phone__icontains=query)
            | Q(user__email__icontains=query)
        )

    ordering = ("created_at", "pk") if status_filter == "pending" else ("-created_at", "-pk")
    page = Paginator(queryset.order_by(*ordering), 20).get_page(request.GET.get("page"))
    return _workspace(
        request, "applications", "Worker applications", workers=page, status_filter=status_filter,
        query=query, statuses=WorkerProfile.Status.choices,
    )


@super_admin_required
def application_detail(request, worker_id):
    worker = get_object_or_404(
        WorkerProfile.objects.select_related("user", "approved_by", "payout_bank").prefetch_related(
            "documents__verified_by",
            "worker_services__service__category",
            "schedules",
        ),
        pk=worker_id,
    )

    documents = list(worker.documents.all())
    requirements = get_approval_requirements(worker)

    checklist = [
        {"label": label, "done": requirements[key]}
        for key, label in APPROVAL_REQUIREMENTS.items()
    ]
    return _workspace(
        request, "application_detail", "Review application", worker=worker, documents=documents,
        checklist=checklist, completed_checks=sum(item["done"] for item in checklist),
        can_approve=worker.status == WorkerProfile.Status.PENDING and requirements["eligible"],
    )


def _back_to_application(request, worker_id):
    # Keep only list filters, never redirect to a user-supplied URL.
    url = reverse("admin_dashboard:application_detail", args=[worker_id])
    query = request.GET.copy()
    for key in list(query):
        if key not in {"q", "status", "page"}:
            del query[key]
    return redirect(f"{url}?{query.urlencode()}" if query else url)


@require_POST
@super_admin_required
def review_document(request, worker_id, document_id):
    worker = get_object_or_404(WorkerProfile, pk=worker_id)
    document = get_object_or_404(WorkerDocument, pk=document_id, worker=worker)
    decision = request.POST.get("decision")
    if worker.status != WorkerProfile.Status.PENDING:
        messages.error(request, "Only pending applications can have documents reviewed.")
    elif decision == "verify":
        document.status = WorkerDocument.Status.VERIFIED
        document.verified_by = request.user
        document.save(update_fields=["status", "verified_by", "updated_at"])
        messages.success(request, "Document marked as verified.")
    elif decision == "reject":
        document.status = WorkerDocument.Status.REJECTED
        document.verified_by = None
        document.save(update_fields=["status", "verified_by", "updated_at"])
        messages.success(request, "Document marked as rejected.")
    else:
        messages.error(request, "Invalid document action.")
    return _back_to_application(request, worker.pk)


@require_POST
@super_admin_required
def verify_service_capabilities(request, worker_id, service_link_id):
    worker = get_object_or_404(WorkerProfile, pk=worker_id)
    link = get_object_or_404(WorkerService, pk=service_link_id, worker=worker)
    if worker.status not in (WorkerProfile.Status.PENDING, WorkerProfile.Status.APPROVED):
        messages.error(request, "Capabilities can only be reviewed for pending or approved workers.")
    elif not link.capabilities:
        messages.error(request, "No task capabilities were submitted for this service.")
    else:
        link.capabilities_verified = True
        link.save(update_fields=["capabilities_verified", "updated_at"])
        messages.success(request, f"Capabilities verified for {link.service.title}.")
    return _back_to_application(request, worker.pk)


@require_POST
@super_admin_required
def approve_application(request, worker_id):
    result = approve_worker(worker_id, request.user)

    if result["status"] == "approved":
        worker = result["worker"]
        messages.success(
            request,
            f"{worker.user.name or worker.user.phone} has been approved.",
        )
    elif result["status"] == "ineligible":
        messages.error(
            request,
            "This application cannot be approved yet. Missing requirements: "
            + "; ".join(result["requirements"]["missing"]),
        )
    elif result["status"] == "already_processed":
        messages.error(request, "This application is no longer pending.")
    else:
        messages.error(request, "This worker application could not be found.")

    return _back_to_application(request, worker_id)

@require_POST
@super_admin_required
def reject_application(request, worker_id):
    reason = request.POST.get("reason", "").strip()
    worker = get_object_or_404(WorkerProfile, pk=worker_id)
    if worker.status != WorkerProfile.Status.PENDING:
        messages.error(request, "Only pending applications can be rejected.")
    elif not reason:
        messages.error(request, "Please enter a rejection reason.")
    else:
        worker.status = WorkerProfile.Status.REJECTED
        worker.rejection_reason = reason
        worker.is_online = False
        worker.save(update_fields=["status", "rejection_reason", "is_online", "updated_at"])
        messages.success(request, "Worker application rejected.")
    return _back_to_application(request, worker_id)
