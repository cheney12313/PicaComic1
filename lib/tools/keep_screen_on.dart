import 'package:flutter/services.dart';
import 'package:pica_comic/foundation/app.dart';


void setKeepScreenOn() async{
  if(!App.isMobile)  return;
  var channel = const MethodChannel("com.github.pacalini.pica_comic/keepScreenOn");
  await channel.invokeMethod("set");
}

void cancelKeepScreenOn() async{
  if(!App.isMobile)  return;
  var channel = const MethodChannel("com.github.pacalini.pica_comic/keepScreenOn");
  await channel.invokeMethod("cancel");
}

/// 导入/导出这类要跑几分钟的任务: 屏幕常亮 + partial wakelock。
///
/// 只设 FLAG_KEEP_SCREEN_ON 顶不住用户按电源键 —— 屏幕一黑设备就挂起,
/// 解压/压缩被冻在半路, 耗时完全没法预估。所以两个都要。
void beginIoKeepAwake() async{
  if(!App.isMobile)  return;
  // setKeepScreenOn 本身返回 void, 不用 await
  setKeepScreenOn();
  const MethodChannel("pica_comic/ioKeepAwake").invokeMethod("acquire");
}

void endIoKeepAwake() async{
  if(!App.isMobile)  return;
  cancelKeepScreenOn();
  const MethodChannel("pica_comic/ioKeepAwake").invokeMethod("release");
}
