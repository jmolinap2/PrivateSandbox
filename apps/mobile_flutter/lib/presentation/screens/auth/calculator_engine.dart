/// A small four-function calculator with the usual operator precedence. It has
/// to really work: a calculator that can't add gives the disguise away.
class CalculatorEngine {
  static const operators = ['+', '−', '×', '÷'];
  static const _maxLength = 40;

  String _input = '';
  bool _failed = false;

  String get display => _failed ? 'Error' : (_input.isEmpty ? '0' : _input);

  /// The typed digits when the input is nothing but digits — which is how the
  /// PIN is entered.
  String? get plainNumber =>
      !_failed && RegExp(r'^\d+$').hasMatch(_input) ? _input : null;

  void press(String key) {
    if (_failed) {
      _input = '';
      _failed = false;
    }
    switch (key) {
      case 'C':
        _input = '';
      case '⌫':
        if (_input.isNotEmpty) _input = _input.substring(0, _input.length - 1);
      case '=':
        _evaluate();
      case '+' || '−' || '×' || '÷':
        if (_input.isEmpty) return;
        if (_endsWithOperator) _input = _input.substring(0, _input.length - 1);
        _input += key;
      case '.':
        final number = _lastNumber;
        if (number.contains('.')) return;
        _input += number.isEmpty ? '0.' : '.';
      case '%':
        final number = _lastNumber;
        final value = double.tryParse(number);
        if (value == null) return;
        _input = _input.substring(0, _input.length - number.length) + _format(value / 100);
      default:
        if (_input.length < _maxLength) _input += key;
    }
  }

  bool get _endsWithOperator =>
      _input.isNotEmpty && operators.contains(_input[_input.length - 1]);

  String get _lastNumber => RegExp(r'[0-9.]*$').firstMatch(_input)?.group(0) ?? '';

  void _evaluate() {
    var expression = _input;
    if (_endsWithOperator) expression = expression.substring(0, expression.length - 1);
    if (expression.isEmpty) return;
    // Digits alone stay exactly as typed (leading zeros included).
    if (!expression.split('').any(operators.contains)) return;

    // A leading "-" can only come from an earlier negative result.
    final tokens = RegExp(r'^-[0-9.]+|[0-9.]+|[+−×÷]')
        .allMatches(expression)
        .map((m) => m.group(0)!)
        .toList();
    final first = tokens.isEmpty ? null : double.tryParse(tokens.first);
    if (first == null) return;

    // × and ÷ bind tighter: fold them into terms, then add the terms.
    final terms = <double>[first];
    for (var i = 1; i + 1 < tokens.length; i += 2) {
      final value = double.tryParse(tokens[i + 1]);
      if (value == null) return;
      switch (tokens[i]) {
        case '×':
          terms.last = terms.last * value;
        case '÷':
          terms.last = terms.last / value;
        case '+':
          terms.add(value);
        case '−':
          terms.add(-value);
      }
    }
    final result = terms.fold<double>(0, (sum, term) => sum + term);
    if (!result.isFinite) {
      _input = '';
      _failed = true;
      return;
    }
    _input = _format(result);
  }

  static String _format(double value) {
    if (value == value.roundToDouble() && value.abs() < 1e15) {
      return value.round().toString();
    }
    return value.toStringAsFixed(8).replaceFirst(RegExp(r'\.?0+$'), '');
  }
}
