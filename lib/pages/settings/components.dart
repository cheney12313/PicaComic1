part of pica_settings;

class SwitchSetting extends StatefulWidget {
  const SwitchSetting(
      {required this.title,
      this.subTitle,
      required this.icon,
      required this.settingsIndex,
      super.key});

  final String title;

  final String? subTitle;

  final Widget icon;

  final int settingsIndex;

  @override
  State<SwitchSetting> createState() => _SwitchSettingState();
}

class _SwitchSettingState extends State<SwitchSetting> {
  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text(widget.title),
      subtitle: widget.subTitle == null ? null : Text(widget.subTitle!),
      leading: widget.icon,
      trailing: Switch(
        value: appdata.settings[widget.settingsIndex] == '1',
        onChanged: (value) {
          setState(() {
            appdata.settings[widget.settingsIndex] = value ? '1' : '0';
            appdata.updateSettings();
          });
        },
      ),
    );
  }
}

class SettingsTitle extends StatelessWidget {
  const SettingsTitle(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text(text),
    );
  }
}

class NewPageSetting extends StatelessWidget {
  const NewPageSetting(
      {required this.title,
      required this.onTap,
      required this.icon,
      super.key});

  final String title;

  final VoidCallback onTap;

  final Widget icon;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: icon,
      title: Text(title),
      onTap: onTap,
      trailing: const Icon(Icons.arrow_right),
    );
  }
}

class SelectSettingWithAppdata extends StatelessWidget {
  const SelectSettingWithAppdata({
    super.key,
    required this.icon,
    required this.title,
    required this.settingsIndex,
    required this.options,
    this.onChanged,
  });

  final Widget icon;

  final String title;

  final int settingsIndex;

  final List<String> options;

  final void Function()? onChanged;

  @override
  Widget build(BuildContext context) {
    return SelectSetting(
      leading: icon,
      title: title,
      values: options,
      onChanged: (i) {
        appdata.settings[settingsIndex] = i.toString();
        appdata.updateSettings();
        onChanged?.call();
      },
      initialValue: int.parse(appdata.settings[settingsIndex]),
    );
  }
}

class SelectSetting extends StatelessWidget {
  const SelectSetting({
    super.key,
    required this.leading,
    required this.title,
    required this.values,
    required this.onChanged,
    required this.initialValue,
  });

  final Widget leading;

  final String title;

  final List<String> values;

  final void Function(int i) onChanged;

  final int initialValue;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constrains) {
        bool small = constrains.maxWidth < 400;
        if (small) {
          return _SelectTile(
            icon: leading,
            title: title,
            options: values,
            onChange: onChanged,
            initialValue: initialValue,
          );
        }
        return ListTile(
          leading: leading,
          title: Text(title),
          trailing: Select(
            width: 136,
            initialValue: initialValue,
            onChange: onChanged,
            values: values,
          ),
        );
      },
    );
  }
}

class _SelectTile extends StatefulWidget {
  const _SelectTile({
    required this.icon,
    required this.title,
    required this.initialValue,
    required this.options,
    this.onChange,
  });

  final Widget icon;

  final String title;

  final int initialValue;

  final List<String> options;

  final void Function(int i)? onChange;

  @override
  State<_SelectTile> createState() => _SelectTileState();
}

class _SelectTileState extends State<_SelectTile> {
  var value = -1;

  @override
  void initState() {
    value = widget.initialValue;
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: widget.icon,
      title: Text(widget.title),
      subtitle: Text(value == -1 ? "无".tl : widget.options[value]),
      onTap: showOptions,
      trailing: const Icon(Icons.arrow_drop_down),
    );
  }

  void showOptions() {
    final renderBox = context.findRenderObject() as RenderBox;
    var offset = renderBox.localToGlobal(Offset.zero);
    showMenu<int>(
      context: App.globalContext!,
      initialValue: value == -1 ? null : value,
      position: RelativeRect.fromLTRB(
        offset.dx + renderBox.size.width,
        offset.dy,
        offset.dx + renderBox.size.width,
        offset.dy,
      ),
      color: context.colorScheme.surfaceContainerLowest,
      items: [
        for (int i = 0; i < widget.options.length; i++)
          PopupMenuItem(
            value: i,
            height: 42,
            onTap: () {
              setState(() {
                value = i;
              });
              widget.onChange?.call(i);
            },
            child: Text(widget.options[i]),
          )
      ],
    );
  }
}

/// 并行导入导出的策略选择: 自动 / 关闭 / 强制并行.
///
/// 单独写一个组件而不是用 [SelectSettingWithAppdata]: 三个选项的中文比较长,
/// 下拉框固定 136px 宽会截断, 这里用弹窗列表更清楚.
class ParallelIoSetting extends StatefulWidget {
  const ParallelIoSetting({super.key});

  @override
  State<ParallelIoSetting> createState() => _ParallelIoSettingState();
}

class _ParallelIoSettingState extends State<ParallelIoSetting> {
  static const _labels = [
    "自动",
    "关闭",
    "强制并行",
  ];

  static const _descriptions = [
    "按备份规模自行判断, 小备份仍走单线程",
    "始终单线程, 与旧版本行为一致",
    "不管规模都并行, 仅建议在慢速存储上使用",
  ];

  @override
  Widget build(BuildContext context) {
    final mode = appdata.parallelIoMode;
    return ListTile(
      leading: const Icon(Icons.bolt),
      title: Text("并行导入导出".tl),
      subtitle: Text("${_labels[mode].tl} · ${_descriptions[mode].tl}"),
      trailing: const Icon(Icons.arrow_right),
      onTap: () {
        showDialog(
          context: context,
          builder: (dialogContext) => SimpleDialog(
            title: Text("并行导入导出".tl),
            children: List.generate(
              3,
              (i) => RadioListTile<int>(
                value: i,
                groupValue: mode,
                title: Text(_labels[i].tl),
                subtitle: Text(_descriptions[i].tl),
                onChanged: (value) {
                  Navigator.of(dialogContext).pop();
                  if (value == null || value == mode) {
                    return;
                  }
                  setState(() {
                    appdata.settings[91] = value.toString();
                    appdata.writeData();
                  });
                },
              ),
            ),
          ),
        );
      },
    );
  }
}
