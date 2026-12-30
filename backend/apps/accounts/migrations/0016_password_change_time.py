from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("accounts", "0015_support_ticket")]
    operations = [
        migrations.AddField(
            model_name="user", name="last_password_change",
            field=models.DateTimeField(null=True, editable=False),
        ),
    ]
