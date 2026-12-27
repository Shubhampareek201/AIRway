import 'package:airway/core/localization/airway_text.dart';

/// UI and request rules mirror the server's balance-only wallet policy.
abstract final class WalletPolicy {
  static bool allows(String stage) => stage == 'balance';

  static String get advance => AirwayText.tr(
    'Pay the advance online. You can use your wallet for the final balance only.',
    'अग्रिम भुगतान ऑनलाइन करें। वॉलेट सिर्फ़ अंतिम बकाया चुकाने के लिए इस्तेमाल कर सकते हैं।',
  );

  static String get use => AirwayText.tr(
    'Use wallet funds only for the final balance after the online advance.',
    'ऑनलाइन अग्रिम भुगतान के बाद वॉलेट का इस्तेमाल सिर्फ़ अंतिम बकाया के लिए करें।',
  );

  static String get noCash => AirwayText.tr(
    'Wallet funds cannot be withdrawn as cash or transferred to a bank account or another person.',
    'वॉलेट के पैसे नकद नहीं निकाल सकते और न ही बैंक खाते या किसी दूसरे व्यक्ति को भेज सकते हैं।',
  );

  static String get separate => AirwayText.tr(
    'Pay separately online or add this amount to the final balance to use your wallet.',
    'अलग से ऑनलाइन भुगतान करें या वॉलेट इस्तेमाल करने के लिए इसे अंतिम बकाया में जोड़ें।',
  );

  static String get onlineOnly => AirwayText.tr(
    'Online payment only. Your wallet is available for final balances only.',
    'केवल ऑनलाइन भुगतान करें। वॉलेट सिर्फ़ अंतिम बकाया के लिए उपलब्ध है।',
  );
}
