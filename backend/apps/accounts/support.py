from rest_framework import serializers
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from .models import SupportTicket


class SupportRequestSerializer(serializers.Serializer):
    request_id = serializers.UUIDField()
    message = serializers.CharField(max_length=2000)


class SupportTicketSerializer(serializers.ModelSerializer):
    class Meta:
        model = SupportTicket
        fields = ("id", "message", "status", "response", "created_at")


class SupportTicketView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        tickets = SupportTicket.objects.filter(user=request.user).order_by("-pk")
        return Response(SupportTicketSerializer(tickets, many=True).data)

    def post(self, request):
        form = SupportRequestSerializer(data=request.data)
        form.is_valid(raise_exception=True)
        message = form.validated_data["message"]
        ticket, created = SupportTicket.objects.get_or_create(
            user=request.user, request_id=form.validated_data["request_id"], defaults={"message": message},
        )
        if ticket.message != message:
            return Response({"detail": "This request reference already belongs to another message."}, status=409)
        return Response(SupportTicketSerializer(ticket).data, status=201 if created else 200)
