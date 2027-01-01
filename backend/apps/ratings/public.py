from django.db.models import Avg, Count, F, Window
from django.db.models.functions import RowNumber

from apps.ratings.models import BookingRating
from apps.workers.eligibility import mask_personal_contact_details


def customer_reputations(customer_ids):
    """Two queries per page. Limit nonempty comments independently per customer."""
    result = {pk: {
        "customer_rating_average": None, "customer_rating_count": 0,
        "customer_rating_comments": [],
    } for pk in customer_ids}
    ratings = BookingRating.objects.filter(
        rated_id__in=result.keys(), rating_type="worker", booking__status="completed",
    )
    for row in ratings.order_by().values("rated_id").annotate(average=Avg("rating"), total=Count("id")):
        result[row["rated_id"]].update(
            customer_rating_average=round(float(row["average"]), 2),
            customer_rating_count=row["total"],
        )
    comments = ratings.exclude(comment="").annotate(
        rank=Window(RowNumber(), partition_by=[F("rated_id")],
                    order_by=[F("created_at").desc(), F("pk").desc()]),
    ).filter(rank__lte=3).order_by("rated_id", "rank")
    for pk, comment in comments.values_list("rated_id", "comment"):
        result[pk]["customer_rating_comments"].append(mask_personal_contact_details(comment))
    return result


def customer_reputation_summary(customer):
    return customer_reputations([customer.pk])[customer.pk]
