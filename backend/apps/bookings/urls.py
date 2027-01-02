from django.urls import path, include
from rest_framework.routers import DefaultRouter

from .extra_work import CustomerExtraWorkListView, CustomerExtraWorkDecisionView
from .disputes import (
    BookingDisputeListCreateView, BookingDisputeDetailView,
    BookingDisputeEvidenceUploadView, BookingDisputeEvidencePhotoView,
    BookingDisputeReworkDecisionView,
)

from .views import (
    BookingViewSet,
    CustomerCartView,
    CustomerCartItemView,
    CustomerCheckoutView,
    CustomerOrderDetailView,
    CustomerOrderListView,
    CustomerServiceStartOTPView,
    CustomerAppointmentGroupCancelView,
    CustomerCartIssuePhotoView,
    CustomerCartFormPhotoView,
    BookingIssuePhotoView,
    BookingWorkEvidencePhotoView,
    CustomerRecurringWashPlanCancelView,
    CustomerRecurringWashVisitRescheduleView,
)

router = DefaultRouter()
router.register(r"", BookingViewSet, basename="booking")

from .follow_up import ContinueWaiting, RequestMatchingHelp
from .visit_codes import CustomerHomeVisitsView
from .availability_interest import AvailabilityInterestView, AvailabilityInterestDetailView
from .emergency_replacement import EmergencyReplacementView
from .repeat_reminders import RepeatReminderView

urlpatterns = [
    path("<int:booking_id>/repeat-reminder/", RepeatReminderView.as_view(), name="repeat-reminder"),
    path("<int:booking_id>/replacement/", EmergencyReplacementView.as_view(), name="emergency-replacement"),
    path("availability-interests/", AvailabilityInterestView.as_view(), name="availability-interests"),
    path("availability-interests/<int:interest_id>/", AvailabilityInterestDetailView.as_view(), name="availability-interest-detail"),
    path("home-visits/", CustomerHomeVisitsView.as_view(), name="customer-home-visits"),
    path("<int:booking_id>/continue-waiting/", ContinueWaiting.as_view(), name="booking-continue-waiting"),
    path("<int:booking_id>/matching-help/", RequestMatchingHelp.as_view(), name="booking-matching-help"),
    path("disputes/", BookingDisputeListCreateView.as_view(), name="booking-dispute-list-create"),
    path("disputes/<int:dispute_id>/", BookingDisputeDetailView.as_view(), name="booking-dispute-detail"),
    path("disputes/<int:dispute_id>/evidence/", BookingDisputeEvidenceUploadView.as_view(), name="booking-dispute-evidence-upload"),
    path("disputes/<int:dispute_id>/rework-decision/", BookingDisputeReworkDecisionView.as_view(), name="booking-dispute-rework-decision"),
    path("dispute-evidence/<int:evidence_id>/photo/", BookingDisputeEvidencePhotoView.as_view(), name="booking-dispute-evidence-photo"),
    path("cart/", CustomerCartView.as_view(), name="customer-cart"),
    path("cart/checkout/", CustomerCheckoutView.as_view(), name="customer-cart-checkout"),
    path("orders/", CustomerOrderListView.as_view(), name="customer-order-list"),
    path("orders/<int:order_id>/", CustomerOrderDetailView.as_view(), name="customer-order-detail"),
    path("<int:booking_id>/service-start-otp/", CustomerServiceStartOTPView.as_view(), name="customer-service-start-otp"),
    path("appointment-groups/<int:group_id>/cancel/", CustomerAppointmentGroupCancelView.as_view(), name="customer-appointment-group-cancel"),
    path("<int:booking_id>/extra-work/", CustomerExtraWorkListView.as_view(), name="customer-extra-work-list"),
    path("extra-work/<int:extra_work_id>/decision/", CustomerExtraWorkDecisionView.as_view(), name="customer-extra-work-decision"),
    path("recurring-plans/<int:plan_id>/cancel/", CustomerRecurringWashPlanCancelView.as_view(), name="recurring-plan-cancel"),
    path("recurring-visits/<int:visit_id>/reschedule/", CustomerRecurringWashVisitRescheduleView.as_view(), name="recurring-visit-reschedule"),
    path("cart/items/<int:item_id>/", CustomerCartItemView.as_view(), name="customer-cart-item"),
    path("cart/items/<int:item_id>/issue-photo/", CustomerCartIssuePhotoView.as_view(), name="customer-cart-issue-photo"),
    path("cart/items/<int:item_id>/form-photos/<slug:field_key>/", CustomerCartFormPhotoView.as_view(), name="customer-cart-form-photo"),
    path("issue-photos/<int:booking_id>/", BookingIssuePhotoView.as_view(), name="booking-issue-photo"),
    path("work-evidence/<int:evidence_id>/photo/", BookingWorkEvidencePhotoView.as_view(), name="booking-work-evidence-photo"),
    path("", include(router.urls)),
]
