import '../bridge/assistant_models.dart';
import '../bridge/fake_bridge_client.dart';
import '../l10n/generated/app_localizations.dart';

/// The fake client's invented people in the app's language.
DemoPeople demoPeople(AppLocalizations l) => DemoPeople(
  colleague1: l.mobileDemoPeopleColleague1,
  colleague2: l.mobileDemoPeopleColleague2,
  colleague3: l.mobileDemoPeopleColleague3,
  patientFirst: l.mobileDemoPeoplePatientFirst,
  patientLast: l.mobileDemoPeoplePatientLast,
  father1: l.mobileDemoPeopleFather1,
  father2: l.mobileDemoPeopleFather2,
  other: l.mobileDemoPeopleOther,
  missingFirst: l.mobileDemoPeopleMissingFirst,
  missingLast: l.mobileDemoPeopleMissingLast,
  alert1: l.mobileDemoPeopleAlert1,
  alert2: l.mobileDemoPeopleAlert2,
  request: l.mobileAssistantExample1,
  reply: l.mobileDemoReply,
  spoken: l.mobileDemoSpoken,
  amount: AmountText(main: l.mobileDemoAmountsMain, words: l.mobileDemoAmountsWords, other: l.mobileDemoAmountsOther),
  smallAmount: AmountText(
    main: l.mobileDemoAmountsSmall,
    words: l.mobileDemoAmountsSmallWords,
    other: l.mobileDemoAmountsSmallOther,
  ),
  debt: l.mobileDemoAmountsDebt,
  remainder: l.mobileDemoAmountsRemainder,
);
