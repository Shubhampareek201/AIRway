from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("bookings", "0043_waiting_confirmed")]

    operations = [
        migrations.AlterField(
            model_name="bookingfollowup",
            name="kind",
            field=models.CharField(
                max_length=16,
                choices=[
                    ("dispatch", "Professional needed"),
                    ("refund", "Cancellation refund"),
                    ("rewards", "Reward settlement"),
                    ("collection", "Balance collection"),
                    ("reminder", "Appointment reminder"),
                    ("dispute", "Complaint escalation"),
                    ("reward_review", "Reward refund review"),
                ],
            ),
        ),
    ]
