from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("bookings", "0042_worker_offer_alerts")]

    operations = [
        migrations.AddField(
            model_name="bookingfollowup",
            name="waiting_confirmed_at",
            field=models.DateTimeField(null=True, blank=True, editable=False),
        ),
    ]
