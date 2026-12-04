
from django.urls import path
from rest_framework_simplejwt.views import TokenRefreshView

from .support import SupportTicketView
from .views import (
    AddressDetailView,
    AddressListView,
    AccountProfileView,
    AccountLanguageView,
    CustomerReferralView,
    LegalConsentView,
    AccountDeletionRequestView,
    ChangePasswordView,
    CityListView,
    CurrentUserView,
    DeviceTokenView,
    FirebaseLoginView,
    FavoriteServiceListCreateView,
    FavoriteServiceDetailView,
    ForgotPasswordView,
    GeoapifyAutocompleteView,
    LocationReverseView,
    LocationSearchView,
    LoginView,
    ProfileCompletionView,
    RegisterView,
    ResetPasswordView,
    SetDefaultAddressView,
    SwitchModeView,
    CustomerVehicleListCreateView,
    CustomerVehicleDetailView,
    SetDefaultCustomerVehicleView,
    VerifyForgotOTPView,
    ZoneListView,
)

urlpatterns = [
    path("support/", SupportTicketView.as_view(), name="account-support"),
    path("register/", RegisterView.as_view(), name="register"),
    path("login/", LoginView.as_view(), name="login"),
    path("profile-complete/", ProfileCompletionView.as_view(), name="profile-complete"),
    path("profile/", AccountProfileView.as_view(), name="account-profile"),
    path("language/", AccountLanguageView.as_view(), name="account-language"),
    path("referrals/", CustomerReferralView.as_view(), name="customer-referrals"),
    path("legal-consent/", LegalConsentView.as_view(), name="legal-consent"),
    path("delete-account/", AccountDeletionRequestView.as_view(), name="account-deletion-request"),
    path("change-password/", ChangePasswordView.as_view(), name="change-password"),
    path("forgot-password/", ForgotPasswordView.as_view(), name="forgot-password"),
    path("verify-otp/", VerifyForgotOTPView.as_view(), name="verify-otp"),
    path("reset-password/", ResetPasswordView.as_view(), name="reset-password"),
    path(
        "firebase-login/",
        FirebaseLoginView.as_view(),
        name="firebase-login",
    ),
    path(
        "refresh/",
        TokenRefreshView.as_view(),
        name="token-refresh",
    ),
    path(
        "locations/reverse/",
        LocationReverseView.as_view(),
        name="location-reverse",
    ),
    path(
        "locations/autocomplete/",
        GeoapifyAutocompleteView.as_view(),
        name="location-autocomplete",
    ),
    path(
        "me/",
        CurrentUserView.as_view(),
        name="current-user",
    ),
    path(
        "devices/token/",
        DeviceTokenView.as_view(),
        name="device-token",
    ),
    path(
        "cities/",
        CityListView.as_view(),
        name="city-list",
    ),
    path(
        "zones/",
        ZoneListView.as_view(),
        name="zone-list",
    ),
    path(
        "addresses/",
        AddressListView.as_view(),
        name="address-list",
    ),
    path(
        "addresses/<int:address_id>/set-default/",
        SetDefaultAddressView.as_view(),
        name="address-set-default",
    ),
    path(
        "addresses/<int:address_id>/",
        AddressDetailView.as_view(),
        name="address-detail",
    ),
    path("favorites/", FavoriteServiceListCreateView.as_view(), name="favorite-service-list-create"),
    path("favorites/<int:favorite_id>/", FavoriteServiceDetailView.as_view(), name="favorite-service-detail"),
    path(
        "vehicles/",
        CustomerVehicleListCreateView.as_view(),
        name="customer-vehicle-list-create",
    ),
    path(
        "vehicles/<int:vehicle_id>/set-default/",
        SetDefaultCustomerVehicleView.as_view(),
        name="customer-vehicle-set-default",
    ),
    path(
        "vehicles/<int:vehicle_id>/",
        CustomerVehicleDetailView.as_view(),
        name="customer-vehicle-detail",
    ),
    path(
        "locations/search/",
        LocationSearchView.as_view(),
        name="location-search",
    ),
    path(
        "switch-mode/",
        SwitchModeView.as_view(),
        name="switch-mode",
    ),
]
