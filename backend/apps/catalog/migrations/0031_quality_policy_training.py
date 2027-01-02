from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("catalog", "0030_service_quality_policy")]
    operations = [
        migrations.AddField(
            model_name="servicequalitypolicy",
            name="requires_training_certificate",
            field=models.BooleanField(default=False, help_text="Require a current independently reviewed service training certificate for new matching."),
        ),
    ]
