import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/models/models.dart';

class Migration {
  const Migration();

  Future<Config> run() async {
    final configMap = await preferences.getConfigMap();
    return Config.realFromJson(configMap);
  }
}

const migration = Migration();
