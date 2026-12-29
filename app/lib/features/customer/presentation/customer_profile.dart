part of 'customer_home_screen.dart';

extension _CustomerProfile on _CustomerHomeScreenState {
  Widget _profile(Map<String, dynamic> address) {
    final t = AirwayText.tr;
    final account = _accountData ?? const <String, dynamic>{};
    String field(String key) => account[key]?.toString().trim() ?? '';
    final name = [field('name'), field('full_name'), field('first_name')]
        .where((value) => value.isNotEmpty).firstOrNull;
    final email = field('email');
    final phone = field('phone');
    final photo = field('photo_url');
    final place = addressText(address, landmark: false);
    final language = AirwayLocale.current.languageCode == 'hi' ? 'हिन्दी' : 'English';
    final count = _addresses.length;

    Future<void> open(Widget screen) async {
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
    }

    Future<void> favorites() async {
      await open(FavoriteServicesScreen(addressId: _addressId));
      if (mounted) await _loadFavorites();
    }

    Widget row(IconData icon, String title, VoidCallback? action, {String? subtitle}) =>
        InkWell(onTap: action, child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(children: [
            CustomerIcon(icon),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: CustomerUi.title),
              if (subtitle != null && subtitle.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(subtitle, style: CustomerUi.detail),
              ],
            ])),
            if (action != null) ...[
              const SizedBox(width: 6),
              const Icon(Icons.chevron_right_rounded, color: _Ui.sub, size: 19),
            ],
          ]),
        ));

    Widget section(String title, List<Widget> rows) => Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(title, style: CustomerUi.heading),
        const SizedBox(height: 10),
        CustomerPanel(padding: EdgeInsets.zero, child: Column(children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const Divider(height: 1, indent: 62, endIndent: 14, color: _Ui.line),
            rows[i],
          ],
        ])),
      ]),
    );

    final approved = _workerStatus == 'approved';
    final pending = _workerStatus == 'pending';
    final rejected = _workerStatus == 'rejected';
    final knownWorker = _workerStatus != null && _workerStatus != 'no_profile';
    return CustomerUi.frame(RefreshIndicator(
      color: _Ui.green, onRefresh: _refresh,
      child: ListView(
        key: const PageStorageKey<String>('customer-profile'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
        children: [
          Row(children: [
            Expanded(child: Text(t('Profile', 'प्रोफ़ाइल'), style: CustomerUi.page)),
            IconButton(
              tooltip: t('Refresh account data', 'खाता रीफ़्रेश करें'),
              onPressed: _refresh, icon: const Icon(Icons.refresh_rounded, size: 21),
            ),
            CustomerCartBadge(color: _Ui.ink, onTap: _openCart),
          ]),
          const SizedBox(height: 8),
          if (_profileUnavailable) ...[
            CustomerPanel(
              onTap: _loadCustomerName, color: CustomerUi.soft,
              child: Text(t('Could not refresh your profile. Tap to retry.',
                'प्रोफ़ाइल रीफ़्रेश नहीं हुई। फिर कोशिश करने के लिए टैप करें।'), style: CustomerUi.action),
            ),
            const SizedBox(height: 10),
          ],
          CustomerPanel(
            padding: EdgeInsets.zero,
            child: Column(children: [
              Ink(
                decoration: const BoxDecoration(gradient: AirwayColors.heroGradient),
                child: InkWell(onTap: _editAccountProfile, child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(children: [
                    CircleAvatar(
                      radius: 30, backgroundColor: Colors.white,
                      foregroundImage: photo.isEmpty ? null : NetworkImage(photo),
                      child: name == null
                          ? const Icon(Icons.person_outline_rounded, color: _Ui.green, size: 28)
                          : Text(name.characters.first.toUpperCase(),
                              style: CustomerUi.page.copyWith(color: _Ui.green)),
                    ),
                    const SizedBox(width: 14),
                    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(name ?? t('Your AIRway account', 'आपका AIRway खाता'),
                          maxLines: 2, overflow: TextOverflow.ellipsis, style: CustomerUi.heading),
                      for (final value in [phone, email].where((v) => v.isNotEmpty))
                        Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: CustomerUi.detail),
                      const SizedBox(height: 6),
                      Text(t('Edit profile', 'प्रोफ़ाइल बदलें'), style: CustomerUi.action),
                    ])),
                    const Icon(Icons.edit_outlined, size: 18, color: _Ui.green),
                  ]),
                )),
              ),
            ]),
          ),
          section(t('Your account', 'आपका खाता'), [
            row(Icons.person_outline_rounded, t('Personal information', 'व्यक्तिगत जानकारी'), _editAccountProfile),
            row(Icons.calendar_month_outlined, t('My bookings', 'मेरी बुकिंग'), () => _selectTab(2)),
            row(Icons.favorite_border_rounded, t('Favorite services', 'पसंदीदा सेवाएँ'), favorites),
            row(Icons.star_outline_rounded, t('My ratings', 'मेरी रेटिंग'), () => open(const RatingsScreen())),
            row(Icons.location_on_outlined, t('Saved addresses ($count)', 'सहेजे गए पते ($count)'),
                _selectAddress, subtitle: place.isEmpty ? address['full_address']?.toString() : place),
          ]),
          section(t('Payments & rewards', 'भुगतान और रिवॉर्ड'), [
            row(Icons.account_balance_wallet_outlined, t('Wallet', 'वॉलेट'), () => _selectTab(3)),
            row(Icons.receipt_long_outlined, t('Payments & refunds', 'भुगतान और रिफ़ंड'),
                () => open(const PaymentOptionsScreen()),
                subtitle: t('Dues, offers and order statements', 'बकाया, ऑफ़र और ऑर्डर विवरण')),
            row(Icons.card_giftcard_outlined, t('Share & earn', 'शेयर करें और कमाएँ'),
                () => open(const AccountReferralsScreen()),
                subtitle: t('Earn ₹200 in wallet credit on a friend’s first eligible service over ₹500. They get ₹100.',
                    'दोस्त की ₹500 से अधिक की पहली योग्य सेवा पर आपको ₹200 और दोस्त को ₹100 वॉलेट क्रेडिट।')),
          ]),
          section(t('Settings & help', 'सेटिंग और सहायता'), [
            row(Icons.support_agent_outlined, t('Help & support', 'मदद और सहायता'),
                () => open(HelpSupportScreen(
                  onPrimaryAction: () => _selectTab(2),
                  onSecondaryAction: () => open(const PaymentOptionsScreen()),
                ))),
            row(Icons.notifications_outlined, t('Notifications', 'सूचनाएँ'), _openNotificationPreferences),
            row(Icons.language_rounded, t('App language', 'ऐप की भाषा'),
                () => open(const AccountPreferencesScreen()), subtitle: language),
            row(Icons.lock_outline_rounded, t('Password & security', 'पासवर्ड और सुरक्षा'),
                () => open(const AccountSecurityScreen())),
            row(Icons.description_outlined, t('Terms & privacy', 'नियम और गोपनीयता'),
                () => open(const LegalDocumentsScreen())),
          ]),
          if (_accountData != null && !_profileUnavailable)
            section(t('Work with AIRway', 'AIRway के साथ काम करें'), [
              if (approved)
                row(Icons.work_outline_rounded, _switchingRole
                    ? t('Switching to worker mode…', 'वर्कर मोड पर जा रहे हैं…')
                    : t('Switch to worker mode', 'वर्कर मोड चुनें'),
                    _switchingRole ? null : _switchToWorkerMode)
              else if (pending)
                row(_application.incomplete ? Icons.add_a_photo_outlined : Icons.assignment_outlined,
                    _application.needsPhoto ? t('Add your profile photo', 'प्रोफ़ाइल फ़ोटो जोड़ें')
                    : _application.needsId ? t('Complete ID upload', 'पहचान पत्र अपलोड करें')
                    : _application.documentsKnown ? t('Application under review', 'आवेदन की समीक्षा जारी है')
                    : t('Check application status', 'आवेदन की स्थिति देखें'),
                    _goToWorkerApplication,
                    subtitle: _application.incomplete
                        ? t('Your details are saved. Continue where you left off.',
                            'आपकी जानकारी सेव है। यहीं से आगे बढ़ें।')
                        : t('View verification progress', 'वेरिफ़िकेशन की स्थिति देखें'))
              else if (knownWorker)
                row(Icons.assignment_outlined, rejected ? t('View application decision', 'आवेदन का निर्णय देखें')
                    : t('Worker application', 'वर्कर आवेदन'), _goToWorkerApplication,
                    subtitle: rejected ? _workerRejectionReason : null)
              else
                row(Icons.handyman_outlined, t('Become an AIRway worker', 'AIRway वर्कर बनें'),
                    _goToWorkerApplication,
                    subtitle: t('Choose your services, work areas and weekly hours.',
                        'अपनी सेवाएँ, कार्य क्षेत्र और साप्ताहिक समय चुनें।')),
            ]),
          const SizedBox(height: 22),
          OutlinedButton.icon(
            onPressed: _logout, icon: const Icon(Icons.logout_rounded, size: 18),
            style: OutlinedButton.styleFrom(
              foregroundColor: _Ui.green, minimumSize: const Size(0, 48),
              side: const BorderSide(color: _Ui.line),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            label: Text(t('Log out', 'लॉग आउट')),
          ),
          const SizedBox(height: 6),
          TextButton(
            onPressed: () => open(const AccountDeletionScreen()),
            child: Text(t('Delete account', 'खाता हटाने का अनुरोध'), style: CustomerUi.detail),
          ),
        ],
      ),
    ));
  }
}
