from django.db import migrations, models


def launch_rawatbhata(apps, schema_editor):
    City = apps.get_model("core", "City")
    cities = City.objects.using(schema_editor.connection.alias)
    for city in cities.all():
        if city.name.strip().casefold() == "rawatbhata" and city.state.strip().casefold() == "rajasthan":
            cities.filter(pk=city.pk).update(booking_enabled=True)


class Migration(migrations.Migration):
    dependencies = [
        ("core", "0005_alter_zone_coverage_radius_meters"),
        ("catalog", "0029_alter_historicaladdon_pricing_change_reason_and_more"),
    ]
    operations = [
        migrations.AddField(
            model_name="city", name="booking_enabled",
            field=models.BooleanField(default=False, help_text="Open this city for new service requests after configuring its zones."),
        ),
        migrations.AddField(
            model_name="zone", name="boundary",
            field=models.CharField(choices=[("polygon", "Drawn boundary"), ("radius", "Radius from centre pin")],
                                   default="polygon", max_length=10),
        ),
        migrations.AlterField(
            model_name="zone", name="coverage_radius_meters",
            field=models.PositiveIntegerField(default=5000, help_text="Used only for radius zones. The worker matching distance is separate."),
        ),
        migrations.AddField(
            model_name="zone", name="limit_services",
            field=models.BooleanField(default=False, help_text="Only offer selected services. An empty selection pauses every service here."),
        ),
        migrations.AddField(
            model_name="zone", name="allowed_services",
            field=models.ManyToManyField(blank=True, related_name="coverage_zones", to="catalog.service"),
        ),
        migrations.RunPython(launch_rawatbhata, migrations.RunPython.noop),
    ]
