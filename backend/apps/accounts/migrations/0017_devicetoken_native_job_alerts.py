from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("accounts", "0016_password_change_time")]
    operations = [
        migrations.AddField(
            model_name="devicetoken",
            name="native_job_alerts",
            field=models.BooleanField(default=False),
        ),
    ]
