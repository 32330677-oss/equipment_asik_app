import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/fmt.dart';
import '../../core/json.dart';
import '../../core/theme.dart';
import '../../widgets/lookups.dart';
import '../../widgets/ui.dart';

/// Create / edit a rate card of one machine, with a live "Test this price" calculator.
/// Returns true when saved.
class RateCardFormScreen extends StatefulWidget {
  const RateCardFormScreen({super.key, required this.machine, this.card, this.copyFrom, this.revise});
  final Json machine;
  final Json? card;
  final Json? copyFrom;
  /// Change this card FROM A DATE: the card is closed the day before and a new one starts (history kept).
  final Json? revise;

  static Future<bool?> open(BuildContext context, {required Json machine, Json? card, Json? copyFrom, Json? revise}) =>
      Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => RateCardFormScreen(machine: machine, card: card, copyFrom: copyFrom, revise: revise)));

  @override
  State<RateCardFormScreen> createState() => _RateCardFormScreenState();
}

class _SampleRow {
  _SampleRow(this.status, {double gross = 10, double brk = 1, double breakdown = 0, double standby = 0})
      : gross = TextEditingController(text: _h(gross)),
        brk = TextEditingController(text: _h(brk)),
        breakdown = TextEditingController(text: _h(breakdown)),
        standby = TextEditingController(text: _h(standby));
  String status;
  final TextEditingController gross;
  final TextEditingController brk;
  final TextEditingController breakdown;
  final TextEditingController standby;
  static String _h(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();
}

/// One DNR item: what is paid per unit (trip, ton, m3...), its unit and price.
class _DnrItem {
  final name = TextEditingController();
  final price = TextEditingController();
  String unit = 'trip';
}

/// DNR units (same list as the server).
const dnrUnits = <String, String>{'trip': 'Trip (نقلة)', 't': 'Ton (طن)', 'm3': 'Cubic metre (م³)', 'km': 'Kilometre', 'pc': 'Piece (قطعة)', 'load': 'Load (حمولة)'};

class _RateCardFormScreenState extends State<RateCardFormScreen> {
  final _form = GlobalKey<FormState>();
  PickOption? _contract;
  late String _from;
  String? _to;
  String _mode = 'Hourly';
  // Monthly (16 Nov 2026): '' = one price for both shifts (as before); 'Day' / 'Night' = this card prices that shift only
  String _shift = '';
  final _hourly = TextEditingController();
  final _daily = TextEditingController();
  final _monthly = TextEditingController();
  final _stdHours = TextEditingController(text: '8');
  bool _ot = false;
  // Monthly (11 Oct 2026): pay overtime or not (default ON for a new card), and what the monthly price is divided by
  // 2 Dec 2026: 'No' | 'All' (every extra hour) | 'OffDays' (only hours worked on days off, after covering missing hours)
  String _monthlyOtMode = 'All';
  bool get _monthlyOt => _monthlyOtMode != 'No';
  final _otThreshold = TextEditingController();
  final _otRate = TextEditingController();
  final _otMult = TextEditingController(text: '1');
  final _standbyPct = TextEditingController(text: '50');
  final _breakdownPct = TextEditingController(text: '0');
  String _breakPolicy = 'Deduct';
  String _partial = 'ProRata';
  final _halfDay = TextEditingController();
  final _secondShift = TextEditingController(text: '0');
  String _fuel = 'VendorSupplies';
  final _notes = TextEditingController();
  bool _saving = false;

  // DNR (per-unit prices of the vendor: per trip, per ton...)
  bool get _dnr => _mode == 'DNR';
  bool _dnrAllMachines = false;
  final List<_DnrItem> _dnrItems = [_DnrItem()];

  // test panel
  final List<_SampleRow> _rows = [
    _SampleRow('Working', gross: 10, brk: 1),
    _SampleRow('Working', gross: 8, brk: 1, breakdown: 2),
    _SampleRow('Standby', gross: 0, brk: 0),
  ];
  final _testMonth = TextEditingController(text: Fmt.thisMonth());
  final _holidayDays = TextEditingController(text: '0');
  final _fuelLiters = TextEditingController();
  final _fuelPrice = TextEditingController();
  Json? _result;
  String? _testError;
  bool _testing = false;

  bool get _editing => widget.card != null;
  bool get _revising => widget.revise != null;

  @override
  void initState() {
    super.initState();
    _from = Fmt.today();
    final c = widget.card ?? widget.revise ?? widget.copyFrom;
    if (c != null) {
      if (c.intOrNull('vendor_contract_id') != null) _contract = PickOption(c.intv('vendor_contract_id'), '${c.str('contract_number')}  (${c.str('currency')})');
      if (widget.card != null) {
        _from = c.str('effective_from');
        _to = c.strOrNull('effective_to');
      }
      if (widget.revise != null) {
        final start = c.str('effective_from');
        final today = Fmt.today();
        _from = today.compareTo(start) > 0 ? today : Fmt.dateOf(Fmt.parse(start)!.add(const Duration(days: 1)));
      }
      _mode = c.str('billing_mode', 'Hourly');
      _shift = c.strOrNull('shift_type') ?? '';
    }
    // the values of a real card (a "New DNR price" start carries only the mode and the contract)
    if (c != null && c.containsKey('standard_hours_per_day')) {
      String t(String k) => c.strOrNull(k) == null ? '' : _trim(c.str(k));
      _hourly.text = t('hourly_rate');
      _daily.text = t('daily_rate');
      _monthly.text = t('monthly_rate');
      _stdHours.text = t('standard_hours_per_day');
      _ot = c.flag('overtime_enabled');
      _monthlyOtMode = !c.flag('overtime_enabled') ? 'No' : (c.strOrNull('overtime_scope') == 'OffDays' ? 'OffDays' : 'All');
      _otThreshold.text = t('overtime_threshold_hours');
      _otRate.text = t('overtime_rate');
      _otMult.text = t('overtime_multiplier');
      _standbyPct.text = t('standby_billable_pct');
      _breakdownPct.text = t('breakdown_billable_pct');
      _breakPolicy = c.str('break_policy', 'Deduct');
      _partial = c.str('daily_partial_rule', 'ProRata');
      _halfDay.text = t('half_day_threshold_hours');
      _secondShift.text = t('second_shift_pct').isEmpty ? '0' : t('second_shift_pct');
      _fuel = c.str('fuel_policy', 'VendorSupplies');
      _notes.text = c.str('notes');
    }
    if (_contract == null) _autoContract();
  }

  /// New card: pick the vendor's contract automatically when there is exactly one.
  Future<void> _autoContract() async {
    try {
      final list = await Lookups.contracts(widget.machine.intv('vendor_id'));
      if (mounted && _contract == null && list.length == 1) setState(() => _contract = list.first);
    } catch (_) {}
  }

  Future<List<PickOption>> _contractOptions() async {
    final list = await Lookups.contracts(widget.machine.intv('vendor_id'));
    return [...list, PickOption('__new', '+ New contract for ${widget.machine.str('vendor_name')}', list.isEmpty ? 'This vendor has no contract yet' : null)];
  }

  /// Quick contract creation without leaving the rate card.
  Future<void> _newContract() async {
    final number = TextEditingController();
    var start = _from;
    var currency = 'USD';
    final created = await showFormDialog<Json>(
      context,
      title: 'New contract - ${widget.machine.str('vendor_name')}',
      width: 460,
      onSave: () async => asJson(await Api.I.post('/equipment/vendors/${widget.machine.intv('vendor_id')}/contracts', {
        'contract_number': number.text.trim(), 'start_date': start, 'currency': currency, 'status': 'Active',
      })),
      body: (ctx, set) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        textField(number, 'Contract number', required: true, hint: 'e.g. C-2026-001'),
        const SizedBox(height: 12),
        DateField(label: 'Contract start', value: start, onChanged: (v) => set(() => start = v ?? start)),
        const SizedBox(height: 12),
        Dropdown<String>(label: 'Currency', value: currency, width: null, items: const [
          DropdownMenuItem(value: 'USD', child: Text('USD')),
          DropdownMenuItem(value: 'SYP', child: Text('SYP')),
          DropdownMenuItem(value: 'EUR', child: Text('EUR')),
        ], onChanged: (v) => set(() => currency = v ?? currency)),
      ]),
    );
    if (created == null || !mounted) return;
    setState(() {
      _contract = PickOption(created.intv('vendor_contract_id'), '${created.str('contract_number')}  (${created.str('currency')})');
      if (created.str('start_date').compareTo(_from) > 0) _from = created.str('start_date');
    });
    showSnack(context, 'Contract created.');
  }

  static String _trim(String s) {
    if (!s.contains('.')) return s;
    var r = s.replaceAll(RegExp(r'0+$'), '');
    if (r.endsWith('.')) r = r.substring(0, r.length - 1);
    return r;
  }

  Map<String, dynamic> _card() {
    final m = <String, dynamic>{
      'billing_mode': _mode,
      'hourly_rate': _mode == 'Hourly' ? numOrNull(_hourly) : null,
      'daily_rate': _mode == 'Daily' ? numOrNull(_daily) : null,
      'monthly_rate': _mode == 'Monthly' ? numOrNull(_monthly) : null,
      'shift_type': _mode == 'Monthly' && _shift.isNotEmpty ? _shift : null,
      'standard_hours_per_day': numOrNull(_stdHours),
      // no minimum billable hours: not used by the company (an old value is cleared when the card is saved)
      'min_billable_hours_per_day': null,
      // Monthly: overtime (hours above the hours due) is paid only when switched on, at the overtime price typed or,
      // empty, at the month's hourly price. Off: the extra hours are not paid.
      'overtime_enabled': _mode == 'Monthly' ? _monthlyOt : _ot,
      // Monthly: which extra hours are paid; any other mode (and "No"): All = as every card before
      'overtime_scope': _mode == 'Monthly' && _monthlyOtMode == 'OffDays' ? 'OffDays' : 'All',
      'overtime_threshold_hours': _mode != 'Monthly' && _ot ? numOrNull(_otThreshold) : null,
      'overtime_rate': (_mode == 'Monthly' && _monthlyOt) || (_mode != 'Monthly' && _ot) ? numOrNull(_otRate) : null,
      // Monthly: the price is divided by the working days of the actual month, or by a fixed number of days (e.g. 26)
      'monthly_divisor': _mode == 'Monthly' ? 'MonthDays' : null,
      'overtime_multiplier': _mode != 'Monthly' && _ot ? numOrNull(_otMult) : null,
      'standby_billable_pct': numOrNull(_standbyPct),
      'breakdown_billable_pct': numOrNull(_breakdownPct),
      'break_policy': _breakPolicy,
      'daily_partial_rule': _mode == 'Daily' ? _partial : null,
      'half_day_threshold_hours': _mode == 'Daily' && _partial == 'HalfDayThreshold' ? numOrNull(_halfDay) : null,
      // a second shift the same day (Daily only): work above one day billed at this % of the daily price
      'second_shift_pct': _mode == 'Daily' ? (numOrNull(_secondShift) ?? 0) : 0,
      // the operator is the vendor's business: never priced by us
      'operator_included': true,
      'operator_daily_rate': null,
      'fuel_policy': _fuel,
      'notes': textOrNull(_notes),
    };
    // On edit, nullable fields are sent as null so an old value is cleared; required ones fall back to the stored value.
    const nullable = {'shift_type', 'hourly_rate', 'daily_rate', 'monthly_rate', 'min_billable_hours_per_day', 'overtime_threshold_hours', 'overtime_rate',
      'half_day_threshold_hours', 'operator_daily_rate', 'notes'};
    m.removeWhere((k, v) => v == null && !((_editing || _revising) && nullable.contains(k)));
    return m;
  }

  /// DNR prices are saved apart from the rate card: the machine keeps its time rate card (if any) and is ALSO paid per unit.
  Future<void> _saveDnr() async {
    if (!_form.currentState!.validate()) return;
    if (_contract == null) {
      showSnack(context, 'Choose the vendor contract.', error: true);
      return;
    }
    final items = [
      for (final it in _dnrItems)
        if (it.name.text.trim().isNotEmpty) {'item_name': it.name.text.trim(), 'unit': it.unit, 'unit_price': numOrNull(it.price)},
    ];
    if (items.isEmpty) {
      showSnack(context, 'Add at least one item (what is paid per unit).', error: true);
      return;
    }
    setState(() => _saving = true);
    try {
      await Api.I.post('/equipment/dnr-rates', {
        'vendor_contract_id': _contract!.value,
        if (!_dnrAllMachines) 'equipment_id': widget.machine.intv('equipment_id'),
        'effective_from': _from,
        if (_to != null) 'effective_to': _to,
        if (textOrNull(_notes) != null) 'notes': textOrNull(_notes),
        'items': items,
      });
      if (!mounted) return;
      showSnack(context, '${items.length} DNR price(s) saved. Record the delivery notes in "Delivery notes (DNR)".');
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        showError(context, e);
      }
    }
  }

  Future<void> _save() async {
    if (_dnr) return _saveDnr();
    if (!_form.currentState!.validate()) return;
    if (_contract == null && !_revising) {
      showSnack(context, 'Choose the vendor contract.', error: true);
      return;
    }
    setState(() => _saving = true);
    try {
      if (_revising) {
        await Api.I.post('/equipment/rate-cards/${widget.revise!.intv('rate_card_id')}/revise', {..._card(), 'effective_from': _from});
        if (!mounted) return;
        showSnack(context, 'New prices apply from ${Fmt.date(_from)}. The previous card ends the day before.');
        Navigator.pop(context, true);
        return;
      }
      final body = {..._card(), 'vendor_contract_id': _contract!.value, 'effective_from': _from, if (_to != null) 'effective_to': _to};
      if (_editing) {
        try {
          await Api.I.put('/equipment/rate-cards/${widget.card!.intv('rate_card_id')}', body);
        } on ApiException catch (e) {
          // a draft payroll batch uses this card: the change needs a reason (the batch must then be regenerated)
          final fields = e.details?.obj('fields') ?? <String, dynamic>{};
          if (e.code != 'VALIDATION_ERROR' || !fields.containsKey('reason') || !mounted) rethrow;
          final reason = await promptText(context, 'Why does this rate card change?',
              label: 'Reason (kept in the history)', minLength: 5, help: '${fields['reason']}');
          if (reason == null) {
            if (mounted) setState(() => _saving = false);
            return;
          }
          await Api.I.put('/equipment/rate-cards/${widget.card!.intv('rate_card_id')}', {...body, 'reason': reason});
        }
      } else {
        await Api.I.post('/equipment/machines/${widget.machine.intv('equipment_id')}/rate-cards', body);
      }
      if (!mounted) return;
      showSnack(context, 'Rate card saved.');
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        showError(context, e);
      }
    }
  }

  Future<void> _test() async {
    setState(() { _testing = true; _testError = null; });
    try {
      final liters = numOrNull(_fuelLiters);
      final r = await Api.I.post('/equipment/rate-cards/preview', {
        'rate_card': _card()..removeWhere((k, v) => v == null),
        'sample_rows': [
          for (final s in _rows)
            {
              'day_status': s.status,
              'gross_hours': s.status == 'Absent' || s.status == 'Holiday' ? null : numOrNull(s.gross),
              'break_hours': s.status == 'Working' ? numOrNull(s.brk) : null,
              'breakdown_hours': s.status == 'Working' ? numOrNull(s.breakdown) : null,
              'standby_hours': s.status == 'Working' ? numOrNull(s.standby) : null,
            }..removeWhere((k, v) => v == null),
        ],
        'month': _testMonth.text.trim(),
        'holiday_days': numOrNull(_holidayDays),
        if (liters != null && liters > 0) 'fuel': [{'liters': liters, 'price_per_liter': numOrNull(_fuelPrice) ?? 0}],
      });
      if (!mounted) return;
      setState(() => _result = asJson(r));
    } catch (e) {
      if (!mounted) return;
      setState(() { _result = null; _testError = e is ApiException ? e.message : '$e'; });
    }
    if (mounted) setState(() => _testing = false);
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.machine;
    final wide = MediaQuery.of(context).size.width >= 1100;
    final form = _formCard(m);
    final test = _dnr ? _dnrHelpCard() : _testCard();
    return Scaffold(
      appBar: AppBar(
        title: Text('${_revising ? 'Change prices from a date' : _editing ? 'Correct rate card' : _dnr ? 'New DNR prices' : 'New rate card'} - ${m.machineName}'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: _saving ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.save_rounded),
              label: const Text('Save'),
            ),
          ),
        ],
      ),
      body: Form(
        key: _form,
        child: wide
            ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(flex: 6, child: ListView(padding: const EdgeInsets.all(20), children: [form])),
                Expanded(flex: 5, child: ListView(padding: const EdgeInsets.fromLTRB(0, 20, 20, 20), children: [test])),
              ])
            : ListView(padding: const EdgeInsets.all(16), children: [form, const SizedBox(height: 16), test]),
      ),
    );
  }

  Widget _section(String title, List<Widget> children, {String? hint}) => Padding(
        padding: const EdgeInsets.only(bottom: 18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.w800, color: AppColors.navy)),
          if (hint != null) Padding(padding: const EdgeInsets.only(top: 2), child: Text(hint, style: const TextStyle(color: AppColors.muted, fontSize: 12.5))),
          const SizedBox(height: 10),
          ...children,
        ]),
      );

  Widget _formCard(Json m) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _section('Contract and period', [
            FormGrid(children: [
              PickerField(
                label: 'Vendor contract *',
                valueLabel: _contract?.label,
                icon: Icons.description_rounded,
                clearable: false,
                enabled: !_revising && (!_editing || !(widget.card?.flag('used_in_finalized_payroll') ?? false)),
                load: _contractOptions,
                onChanged: (v) {
                  if (v?.value == '__new') {
                    _newContract();
                  } else {
                    setState(() => _contract = v);
                  }
                },
              ),
              const SizedBox(),
              DateField(label: _revising ? 'New prices apply from *' : 'Effective from *', value: _from, onChanged: (v) => setState(() => _from = v ?? _from)),
              if (!_revising) DateField(label: 'Effective to (open)', value: _to, clearable: true, onChanged: (v) => setState(() => _to = v)),
            ]),
          ], hint: _revising ? 'The current card stays as it is until the day before; invoices already issued keep their prices.' : null),
          _section('Billing', [
            SegmentedButton<String>(
              segments: [
                const ButtonSegment(value: 'Hourly', icon: Icon(Icons.timer_rounded), label: Text('Hourly')),
                const ButtonSegment(value: 'Daily', icon: Icon(Icons.today_rounded), label: Text('Daily')),
                const ButtonSegment(value: 'Monthly', icon: Icon(Icons.calendar_month_rounded), label: Text('Monthly')),
                // 4th kind: per unit (trip, ton...) from delivery notes. Only for new prices (it is saved apart from the card).
                if (!_editing && !_revising) const ButtonSegment(value: 'DNR', icon: Icon(Icons.local_shipping_rounded), label: Text('DNR (per unit)')),
              ],
              selected: {_mode},
              onSelectionChanged: (v) => setState(() => _mode = v.first),
            ),
            const SizedBox(height: 12),
            if (_dnr) ..._dnrFields(),
            if (!_dnr) FormGrid(children: [
              if (_mode == 'Hourly') textField(_hourly, 'Price per hour', number: true, required: true),
              if (_mode == 'Daily') textField(_daily, 'Price per day', number: true, required: true),
              if (_mode == 'Monthly') textField(_monthly, 'Price per month', number: true, required: true),
              if (_mode == 'Monthly')
                Dropdown<String>(label: 'Shift', value: _shift, width: null, items: const [
                  DropdownMenuItem(value: '', child: Text('Both shifts (one monthly price)')),
                  DropdownMenuItem(value: 'Day', child: Text('Day shift only')),
                  DropdownMenuItem(value: 'Night', child: Text('Night shift only')),
                ], onChanged: (v) => setState(() => _shift = v ?? _shift)),
              textField(_stdHours, _mode == 'Monthly' ? 'Working hours per day at the site' : 'Standard hours per day', number: true, required: true, suffix: 'h'),
              if (_mode == 'Daily')
                Dropdown<String>(label: 'Partial day', value: _partial, width: null, items: const [
                  DropdownMenuItem(value: 'ProRata', child: Text('Pro rata of the hours')),
                  DropdownMenuItem(value: 'FullDayIfWorked', child: Text('Full day if it worked')),
                  DropdownMenuItem(value: 'HalfDayThreshold', child: Text('Half day under a threshold')),
                ], onChanged: (v) => setState(() => _partial = v ?? _partial)),
              if (_mode == 'Daily' && _partial == 'HalfDayThreshold') textField(_halfDay, 'Half-day threshold', number: true, required: true, suffix: 'h'),
              if (_mode == 'Daily')
                textField(_secondShift, 'Second shift same day', number: true, suffix: '%', hint: '0 to 100 of the daily price (0 = not paid)'),
            ]),
          ], hint: _dnr
              ? 'DNR = Delivery Note Registry: the vendor is paid per unit written on each delivery note (per trip, per ton...). '
                  'It does not replace the time rate card: the same machine can be paid by the hour for one job and per trip for another.'
              : _mode == 'Monthly'
                  ? 'A normal month: the vendor gets the monthly price whatever the number of working days (24, 26 or 27). '
                      'Hourly price = monthly price / working days of the month (days minus Fridays) / hours per day. '
                      'Every working day is due its hours on its own: missing hours are deducted; extra hours are overtime (if "Pay overtime" is on) '
                      'or, if the Admin decides it on the invoice, cover missing hours. '
                      'A month billed differently (e.g. the vendor is paid the 27th day) gets an EXCEPTION for that machine and month on New invoice batch. '
                      'A machine working Day and Night at two different monthly prices gets two cards: one "Day shift only" and one "Night shift only" '
                      '(same contract, same dates, from the 1st of a month); each shift is then billed as its own monthly contract.'
                  : null),
          if (_mode == 'Monthly') _section('Overtime', [
            const Text('Pay overtime', style: TextStyle(fontWeight: FontWeight.w600)),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'No', label: Text('No')),
                ButtonSegment(value: 'All', label: Text('All extra hours')),
                ButtonSegment(value: 'OffDays', label: Text('Days off only')),
              ],
              selected: {_monthlyOtMode},
              onSelectionChanged: (v) => setState(() => _monthlyOtMode = v.first),
            ),
            Text(
              switch (_monthlyOtMode) {
                'No' => 'Hours above the hours due are NOT paid (shown on the invoice as unpaid extra hours)',
                'OffDays' => 'Only hours worked on days off (Fridays) are paid: they first cover the missing hours of the month, '
                    'the rest is paid. Extra hours on working days are NOT paid.',
                _ => 'Hours above the hours due of the month are paid',
              },
              style: const TextStyle(color: AppColors.muted, fontSize: 12.5),
            ),
            if (_monthlyOt) textField(_otRate, 'Overtime price per hour', number: true, hint: 'empty = the hourly price of the month'),
          ]),
          if (_mode != 'Monthly' && !_dnr) _section('Overtime', [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _ot,
              onChanged: (v) => setState(() => _ot = v),
              title: const Text('Pay overtime'),
              subtitle: const Text('Hours above the threshold are paid at the overtime price'),
            ),
            if (_ot)
              FormGrid(columns: 3, children: [
                textField(_otThreshold, 'Threshold', number: true, suffix: 'h', hint: 'standard hours'),
                textField(_otRate, 'Overtime price / h', number: true, hint: 'or use multiplier'),
                textField(_otMult, 'Multiplier', number: true, suffix: '×'),
              ]),
          ]),
          if (!_dnr) _section('Standby, breakdown and breaks', [
            FormGrid(children: [
              // monthly machines: no standby %; the accountant gives the standby hours on each row (Attendance review)
              if (_mode != 'Monthly') textField(_standbyPct, 'Standby billable', number: true, required: true, suffix: '%'),
              textField(_breakdownPct, 'Breakdown billable', number: true, required: true, suffix: '%'),
              Dropdown<String>(label: 'Breaks', value: _breakPolicy, width: null, items: const [
                DropdownMenuItem(value: 'Deduct', child: Text('Deducted from hours')),
                DropdownMenuItem(value: 'Paid', child: Text('Paid (not deducted)')),
              ], onChanged: (v) => setState(() => _breakPolicy = v ?? _breakPolicy)),
            ]),
          ], hint: _mode == 'Monthly'
              ? 'Standby of a monthly machine: no %. On each standby row the Admin or Accountant gives the hours to pay (at most the hours per day); invoicing waits until they are set.'
              : null),
          if (!_dnr) _section('Fuel', [
            Dropdown<String>(label: 'Fuel', value: _fuel, width: null, items: const [
              DropdownMenuItem(value: 'VendorSupplies', child: Text('Vendor supplies the fuel')),
              DropdownMenuItem(value: 'CompanySuppliesDeducted', child: Text('We supply, deducted from vendor')),
              DropdownMenuItem(value: 'CompanySuppliesFree', child: Text('We supply, free')),
            ], onChanged: (v) => setState(() => _fuel = v ?? _fuel)),
          ]),
          textField(_notes, 'Notes', maxLines: 2),
        ]),
      ),
    );
  }

  /// DNR fields: for this machine or for every machine of the vendor, and the items (name, unit, price).
  List<Widget> _dnrFields() => [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _dnrAllMachines,
          onChanged: (v) => setState(() => _dnrAllMachines = v),
          title: Text(_dnrAllMachines ? 'For every machine of ${widget.machine.str('vendor_name')}' : 'For this machine only (${widget.machine.machineName})'),
          subtitle: const Text('A price for every machine of the vendor saves typing it again for each truck.'),
        ),
        const SizedBox(height: 8),
        for (var i = 0; i < _dnrItems.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(flex: 5, child: textField(_dnrItems[i].name, 'What is paid', required: true, hint: 'e.g. Sand transport quarry > S08')),
              const SizedBox(width: 8),
              Expanded(
                flex: 3,
                child: Dropdown<String>(
                  label: 'Per',
                  value: _dnrItems[i].unit,
                  width: null,
                  items: [for (final e in dnrUnits.entries) DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis))],
                  onChanged: (v) => setState(() => _dnrItems[i].unit = v ?? _dnrItems[i].unit),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(flex: 3, child: textField(_dnrItems[i].price, 'Unit price', number: true, required: true)),
              IconButton(
                tooltip: 'Remove',
                onPressed: _dnrItems.length <= 1 ? null : () => setState(() => _dnrItems.removeAt(i)),
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
            ]),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _dnrItems.length >= 30 ? null : () => setState(() => _dnrItems.add(_DnrItem())),
            icon: const Icon(Icons.add_rounded),
            label: const Text('Add item'),
          ),
        ),
      ];

  Widget _dnrHelpCard() {
    final cur = _contract?.label.contains('(') == true ? _contract!.label.split('(').last.replaceAll(')', '').trim() : '';
    return Card(
      color: const Color(0xFFF7F8FC),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Row(children: [
            Icon(Icons.local_shipping_rounded, color: AppColors.gold),
            SizedBox(width: 8),
            Expanded(child: Text('How DNR is paid', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16))),
          ]),
          const SizedBox(height: 10),
          const Text(
            '1. Save the prices here (per trip, per ton...).\n'
            '2. Record every paper delivery note in "Delivery notes (DNR)": number, date, site, item and quantity.\n'
            '3. New invoice batch adds one DNR line per delivery note (quantity x price). A note is paid once only.\n'
            '4. Fuel issued by us to a machine without a time rate card is deducted from its DNR total.',
            style: TextStyle(fontSize: 13, height: 1.5),
          ),
          const Divider(height: 24),
          ListenableBuilder(
            listenable: Listenable.merge([for (final it in _dnrItems) ...[it.name, it.price]]),
            builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final it in _dnrItems)
                if (it.name.text.trim().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(children: [
                      Expanded(child: Text(it.name.text.trim(), style: const TextStyle(fontWeight: FontWeight.w600))),
                      Text('${Fmt.money(numOrNull(it.price), cur.isEmpty ? null : cur)} / ${dnrUnits[it.unit]?.split(' ').first ?? it.unit}',
                          style: const TextStyle(color: AppColors.muted)),
                    ]),
                  ),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _testCard() {
    final r = _result;
    final cur = _contract?.label.contains('(') == true ? _contract!.label.split('(').last.replaceAll(')', '').trim() : '';
    return Card(
      color: const Color(0xFFF7F8FC),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            const Icon(Icons.science_rounded, color: AppColors.gold),
            const SizedBox(width: 8),
            const Expanded(child: Text('Test this price', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16))),
            FilledButton.tonalIcon(
              onPressed: _testing ? null : _test,
              icon: _testing ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.play_arrow_rounded),
              label: const Text('Calculate'),
            ),
          ]),
          const SizedBox(height: 4),
          const Text('Sample days in hours. Nothing is saved.', style: TextStyle(color: AppColors.muted, fontSize: 12.5)),
          const SizedBox(height: 12),
          for (var i = 0; i < _rows.length; i++) _sampleRow(i),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _rows.length >= 31 ? null : () => setState(() => _rows.add(_SampleRow('Working', gross: 9, brk: 1))),
              icon: const Icon(Icons.add_rounded),
              label: const Text('Add day'),
            ),
          ),
          const Divider(),
          FormGrid(columns: 4, children: [
            if (_mode == 'Monthly') textField(_testMonth, 'Month (YYYY-MM)'),
            if (_mode == 'Monthly') textField(_holidayDays, 'Official holidays', number: true, decimal: false),
            if (_fuel == 'CompanySuppliesDeducted') textField(_fuelLiters, 'Fuel litres', number: true),
            if (_fuel == 'CompanySuppliesDeducted') textField(_fuelPrice, 'Price / L', number: true),
          ]),
          if (_testError != null)
            Padding(padding: const EdgeInsets.only(top: 12), child: Text(_testError!, style: const TextStyle(color: AppColors.breakdown))),
          if (r != null) ...[
            const SizedBox(height: 14),
            for (final l in r.list('lines'))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(children: [
                  Expanded(child: Text(l.str('line_type'), style: const TextStyle(fontWeight: FontWeight.w600))),
                  Text('${Fmt.num2(l.dblOrNull('quantity'))} ${l.str('unit')} × ${Fmt.num2(l.dblOrNull('unit_price'))}', style: const TextStyle(color: AppColors.muted, fontSize: 12.5)),
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 110,
                    child: Text(Fmt.num2(l.dblOrNull('amount')), textAlign: TextAlign.right,
                        style: TextStyle(fontWeight: FontWeight.w700, color: l.dbl('amount') < 0 ? AppColors.breakdown : AppColors.ink)),
                  ),
                ]),
              ),
            for (final mo in r.list('monthly'))
              Container(
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: AppColors.gold.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(10)),
                child: Text(
                  '${mo.str('month')}: divided by ${mo.str('divisor', mo.str('working_days'))} working days · hourly price ${mo.dbl('hourly_price').toStringAsFixed(3)} · '
                  'missing ${mo.dbl('month_missing_hours').toStringAsFixed(2)} h · extra ${mo.dbl('month_extra_hours').toStringAsFixed(2)} h · '
                  '${mo.dbl('offset_hours') > 0 ? 'extra hours covering missing hours ${mo.dbl('offset_hours').toStringAsFixed(2)} h · ' : ''}'
                  '${mo.dbl('overtime_hours') > 0 ? 'overtime ${mo.dbl('overtime_hours').toStringAsFixed(2)} h' : mo.dbl('unpaid_extra_hours') > 0 ? '${mo.dbl('unpaid_extra_hours').toStringAsFixed(2)} extra h NOT paid (${mo.strOrNull('overtime_scope') == 'OffDays' ? 'days off only' : 'overtime off'})' : 'no overtime'}',
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
            const Divider(),
            _total('Gross', r.dbl('gross'), cur),
            _total('Deductions', r.dbl('deductions'), cur, color: AppColors.breakdown),
            _total('Net', r.dbl('net'), cur, big: true),
          ],
        ]),
      ),
    );
  }

  Widget _total(String label, double v, String cur, {Color color = AppColors.ink, bool big = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          Expanded(child: Text(label, style: TextStyle(fontWeight: big ? FontWeight.w800 : FontWeight.w600, fontSize: big ? 16 : 14))),
          Text(Fmt.money(v, cur.isEmpty ? null : cur), style: TextStyle(fontWeight: FontWeight.w800, fontSize: big ? 18 : 14, color: big ? AppColors.navy : color)),
        ]),
      );

  Widget _sampleRow(int i) {
    final s = _rows[i];
    final working = s.status == 'Working';
    final timed = s.status != 'Absent' && s.status != 'Holiday';
    Widget small(TextEditingController c, String label) => SizedBox(
          width: 74,
          child: TextField(controller: c, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: label, isDense: true)),
        );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        SizedBox(width: 24, child: Text('${i + 1}', style: const TextStyle(color: AppColors.muted))),
        Dropdown<String>(label: 'Day', value: s.status, width: 130, items: const [
          DropdownMenuItem(value: 'Working', child: Text('Working')),
          DropdownMenuItem(value: 'Standby', child: Text('Standby')),
          DropdownMenuItem(value: 'Breakdown', child: Text('Breakdown')),
          DropdownMenuItem(value: 'Absent', child: Text('Absent')),
          DropdownMenuItem(value: 'Holiday', child: Text('Holiday')),
        ], onChanged: (v) => setState(() => s.status = v ?? s.status)),
        if (timed) small(s.gross, working ? 'Gross h' : 'Hours'),
        if (working) small(s.brk, 'Break h'),
        if (working) small(s.breakdown, 'Bkdn h'),
        if (working) small(s.standby, 'Stby h'),
        IconButton(
          tooltip: 'Remove',
          icon: const Icon(Icons.close_rounded, size: 18),
          onPressed: _rows.length <= 1 ? null : () => setState(() => _rows.removeAt(i)),
        ),
      ]),
    );
  }
}
