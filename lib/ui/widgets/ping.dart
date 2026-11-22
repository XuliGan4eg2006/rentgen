import 'package:material_ui/material_ui.dart';

import '../../models/server.dart';
import '../../theme/tokens.dart';

/// Ping colour: good < 60 ms, medium otherwise, unreachable in red, untested grey.
Color pingColorFor(Server s) => s.pingMs != null
    ? pingColor(s.pingMs)
    : (s.pingFailed ? AppColors2.error : AppColors.disabledPin);

String pingLabel(Server s) =>
    s.pingMs != null ? '${s.pingMs} ms' : (s.pingFailed ? 'Failed' : '—');
