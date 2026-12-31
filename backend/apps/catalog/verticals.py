"""Only advertise deployed order flows. Delivery needs its own cart and settlement."""
from collections.abc import Mapping

from rest_framework.exceptions import ValidationError
from rest_framework.permissions import AllowAny
from rest_framework.response import Response
from rest_framework.views import APIView


SERVICES = "services"
# Reserved namespaces only. A delivery implementation must supply its own
# prices, merchant, stock/availability, fulfillment, tax and refund rules.
DELIVERY = ("food", "grocery")


class AvailableVerticals(APIView):
    permission_classes = [AllowAny]

    def get(self, request):
        return Response({"default": SERVICES, "available": [
            {"id": SERVICES, "fulfillment": "appointment", "checkout": "/api/v1/bookings/cart/checkout/"},
        ]})


class ServiceFlow:
    """Older clients omit the discriminator. Never interpret delivery items as services."""

    def initial(self, request, *args, **kwargs):
        super().initial(request, *args, **kwargs)
        def check(data):
            if isinstance(data, Mapping) and data.get("vertical", SERVICES) != SERVICES:
                raise ValidationError({"vertical": "This endpoint accepts service appointments only."})
        check(request.query_params)
        if request.method in ("POST", "PATCH", "PUT", "DELETE"):
            check(request.data)
            if isinstance(request.data, Mapping) and isinstance(request.data.get("items"), list):
                for item in request.data["items"]:
                    check(item)
