import 'package:airway/core/widgets/customer_ui.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:flutter/material.dart';
import 'package:airway/features/booking/data/booking_api.dart';

/// Shared cart count for customer catalogue screens.
class CustomerCartState {
  CustomerCartState._();

  static final ValueNotifier<int> itemCount = ValueNotifier<int>(0);

  static int _version = 0;

  static void clear() {
    _version++;
    itemCount.value = 0;
  }

  static void updateFromCart(Map<String, dynamic> cart) {
    _version++;
    final items = cart['items'];
    itemCount.value = items is List ? items.length : 0;
  }

  static Future<void> refresh() async {
    final version = ++_version;
    try {
      final value = await BookingApi.getCart();
      if (version == _version) updateFromCart(value);
    } catch (_) {
      // Keep the last known count if a temporary refresh fails.
    }
  }
}

class CustomerCartBadge extends StatefulWidget {
  const CustomerCartBadge({super.key, required this.onTap, this.color});

  final VoidCallback onTap;
  final Color? color;

  @override
  State<CustomerCartBadge> createState() => _CustomerCartBadgeState();
}

class _CustomerCartBadgeState extends State<CustomerCartBadge> {
  @override
  void initState() {
    super.initState();
    CustomerCartState.refresh();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: CustomerCartState.itemCount,
    builder: (context, count, _) => IconButton(
      tooltip: AirwayText.tr('My Cart ($count)', 'मेरी कार्ट ($count)'),
      onPressed: widget.onTap,
      icon: Badge(
        backgroundColor: CustomerUi.accent, textColor: Colors.white,
        isLabelVisible: count > 0,
        label: ExcludeSemantics(child: AnimatedSwitcher(
          duration: CustomerUi.motion(context),
          transitionBuilder: (child, animation) => ScaleTransition(
            scale: CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
            child: child,
          ),
          child: Text(count > 99 ? '99+' : '$count', key: ValueKey(count),
              style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
        )),
        child: Icon(Icons.shopping_bag_outlined, color: widget.color),
      ),
    ),
  );
}

/// Persistent entry point on shopping routes. It never creates an order or
/// estimates a price; the cart remains the source of truth for pricing.
class CustomerMiniCart extends StatelessWidget {
  const CustomerMiniCart({super.key, required this.onTap, this.safeBottom = false});

  final VoidCallback onTap;
  final bool safeBottom;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.viewInsetsOf(context).bottom > 0 ||
        MediaQuery.sizeOf(context).height < 480) return const SizedBox.shrink();
    final t = AirwayText.tr;
    return ValueListenableBuilder<int>(
      valueListenable: CustomerCartState.itemCount,
      builder: (context, count, _) {
        if (count <= 0) return const SizedBox.shrink();
        return SafeArea(
          top: false, bottom: safeBottom,
          child: Material(
            color: CustomerUi.accent,
            child: InkWell(
              onTap: onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 52),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  child: Row(children: [
                    const Icon(Icons.shopping_bag_outlined, color: Colors.white, size: 23),
                    const SizedBox(width: 10),
                    Expanded(child: Text(
                      count == 1 ? t('1 service in cart', 'कार्ट में 1 सेवा')
                          : t('$count services in cart', 'कार्ट में $count सेवाएँ'),
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 14),
                    )),
                    const SizedBox(width: 8),
                    Flexible(child: Text(t('View cart', 'कार्ट देखें'),
                      textAlign: TextAlign.end, style: const TextStyle(color: Colors.white,
                          fontWeight: FontWeight.w800, fontSize: 14))),
                    const Icon(Icons.chevron_right_rounded, color: Colors.white),
                  ]),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
