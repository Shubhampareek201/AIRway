# AIRway service coverage

## Launch checklist

1. Apply the Django migrations. Migration `core.0006_launch_coverage` enables booking for an existing **Rawatbhata, Rajasthan** city record only. An inactive city stays inactive. If the record uses a different name, open **Cities**, verify the record and set **Active** and **Booking enabled**. New cities start closed.
2. Open **Zones** for that city. Confirm each customer boundary on the map. Use a drawn polygon or choose **Radius from centre pin**, click its centre and enter the radius in metres. Existing zones keep polygon mode. A missing boundary or two overlapping active areas block the affected customer pins. Avoid sharing edges where a home might be pinned.
3. Keep **Limit services** off for all eligible services or turn it on and select an explicit list. An empty limited list pauses every service there. An inactive **City service** takes priority over the area list.
4. Review **Worker profiles → Registered service base** for each existing worker. Enter both coordinates of the verified main address if missing. Never substitute a colony centre or the most recent visit. Verify approved services, package skills and working hours. For a move, use **Worker profile → Work settings → Manage work location** and submit a new address and pin. Review it in **Work location requests**. Matching uses the previous location until approval. A rejection needs a reason. Accepted jobs are preserved.
5. Restart the API and any running dispatch processes. Reopen the updated customer and worker apps. Before enabling another city, configure its areas, services and workforce first. Enable city bookings last.

## How a request reaches a worker

The customer's saved service pin must fall inside exactly one active area. Unsupported addresses can still be saved. The catalogue uses the current boundary and checks for a qualified worker with active hours. Specific shifts, blocked times, approved leave and assignment conflicts are checked for the requested slot.

The distance between the worker's registered pin and the customer pin must be **40,000 metres or less** using great-circle distance. The worker's live GPS, previous zone selections and roads do not change that calculation. A worker registered just outside a named area may qualify. Worker signup asks for a main address and map pin. An area name is derived when available.

Normal dispatch follows the existing advance payment rule. A shared appointment requires one qualified worker for all its services and the full duration. Each eligible worker gets an in-app offer, and the server requests a push after commit. Phone delivery depends on device connectivity, notification permission and push configuration.

Switching offline preserves offers. To take one, go online and then select **Accept**. The server rechecks eligibility. The first valid acceptance wins. Pending offers expire at the scheduled start. Visit location sharing is separate. Before acceptance the worker can see the straight-line distance from the approved work pin in kilometres, rounded to the nearest metre, while the exact address and pin remain private.

## Demo verification

- Use one approved online worker and one approved offline worker with the same service, matching hours and valid base pins. Both should see the request after the advance. Only an online worker can accept.
- Move one registered pin outside 40 km in Admin and make a fresh request. That worker must receive no offer, even if the phone is close to the customer.
- Return the pin within range and test a different service, unverified package skill, leave and overlapping job. Each should exclude that worker for the relevant request.
- Pause an area, reload the saved address, then enable it again. Check the catalogue and booking without recreating the address.
- Try a shared appointment where two different workers cover only one service each. Payment should wait until one professional can cover the whole visit or the customer selects separate visits.
