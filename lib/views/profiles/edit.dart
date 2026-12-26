import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/l10n/l10n.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/database.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum _ProfileField { label, url, autoUpdateInterval }

String? validateProfileName(AppLocalizations appLocalizations, String? value) {
  if (value == null || value.isEmpty) {
    return appLocalizations.profileNameNullValidationDesc;
  }
  return null;
}

Future<void> showEditProfile(BuildContext context, Profile profile) =>
    showExtend<void>(
      context,
      builder: (context) => SheetProvider.of(context)!.copyWith(
        onClose: () => Navigator.maybePop(context),
        child: EditProfileView(profile: profile),
      ),
    );

class EditProfileView extends ConsumerStatefulWidget {
  final Profile profile;

  const EditProfileView({super.key, required this.profile});

  @override
  ConsumerState<EditProfileView> createState() => _EditProfileViewState();
}

class _EditProfileViewState extends ConsumerState<EditProfileView> {
  late final TextEditingController _labelController;
  late final TextEditingController _urlController;
  late final TextEditingController _autoUpdateDurationController;
  late bool _autoUpdate;
  bool _attempted = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _labelController = TextEditingController(text: widget.profile.label);
    _urlController = TextEditingController(text: widget.profile.url);
    _autoUpdate = widget.profile.autoUpdate;
    _autoUpdateDurationController = TextEditingController(
      text: widget.profile.autoUpdateDuration.inMinutes.toString(),
    );
  }

  @override
  void dispose() {
    _labelController.dispose();
    _urlController.dispose();
    _autoUpdateDurationController.dispose();
    super.dispose();
  }

  ({_ProfileField field, String message})? _issue(
    AppLocalizations appLocalizations,
  ) {
    final labelError = validateProfileName(
      appLocalizations,
      _labelController.text,
    );
    if (labelError != null) {
      return (field: _ProfileField.label, message: labelError);
    }
    if (widget.profile.type != ProfileType.url) {
      return null;
    }
    final url = _urlController.text;
    if (url.isEmpty) {
      return (
        field: _ProfileField.url,
        message: appLocalizations.profileUrlNullValidationDesc,
      );
    }
    if (!url.isUrl) {
      return (
        field: _ProfileField.url,
        message: appLocalizations.profileUrlInvalidValidationDesc,
      );
    }
    if (!_autoUpdate) {
      return null;
    }
    final interval = _autoUpdateDurationController.text;
    if (interval.isEmpty) {
      return (
        field: _ProfileField.autoUpdateInterval,
        message: appLocalizations.profileAutoUpdateIntervalNullValidationDesc,
      );
    }
    if ((int.tryParse(interval) ?? 0) <= 0) {
      return (
        field: _ProfileField.autoUpdateInterval,
        message:
            appLocalizations.profileAutoUpdateIntervalInvalidValidationDesc,
      );
    }
    return null;
  }

  void _handleChanged(String _) {
    if (_attempted) {
      setState(() {});
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    if (_issue(context.appLocalizations) != null) {
      setState(() => _attempted = true);
      return;
    }
    setState(() => _saving = true);
    try {
      final current =
          ref.read(profilesProvider).getProfile(widget.profile.id) ??
          widget.profile;
      final interval = int.tryParse(_autoUpdateDurationController.text);
      final profile = current.copyWith(
        url: _urlController.text,
        label: _labelController.text,
        autoUpdate: _autoUpdate,
        autoUpdateDuration: interval != null && interval > 0
            ? Duration(minutes: interval)
            : current.autoUpdateDuration,
      );
      final profilesAction = ref.read(profilesActionProvider.notifier);
      if (current.url == profile.url) {
        profilesAction.putProfile(profile);
      } else {
        unawaited(
          globalState.safeRun(() async {
            await Future.delayed(commonDuration);
            await profilesAction.saveProfile(profile);
          }),
        );
      }
      if (mounted) {
        Navigator.of(context).pop();
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.appLocalizations;
    final issue = _attempted ? _issue(l) : null;
    final isUrl = widget.profile.type == ProfileType.url;
    return Scaffold(
      title: l.edit,
      confirmationAction: IconButtonData(
        glyph: AppGlyphs.check,
        tooltip: l.save,
        isLoading: _saving,
        onPressed: _saving ? null : _save,
      ),
      body: SectionsView(
        shrinkWrap: true,
        bottom: 20,
        banner: ErrorBanner(message: issue?.message),
        children: [
          generateSection(
            items: [
              FormRow(
                title: l.name,
                invalid: issue?.field == _ProfileField.label,
                trailing: FormRowTextField(
                  controller: _labelController,
                  hintText: l.required,
                  textInputAction: TextInputAction.next,
                  inputFormatters: TextInputLimits.limit(TextInputLimits.name),
                  onChanged: _handleChanged,
                ),
              ),
              if (isUrl)
                FormRow(
                  title: l.url,
                  invalid: issue?.field == _ProfileField.url,
                  trailing: FormRowTextField(
                    controller: _urlController,
                    hintText: l.required,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    enableIMEPersonalizedLearning: false,
                    onChanged: _handleChanged,
                  ),
                ),
            ],
          ),
          if (isUrl)
            generateSection(
              items: [
                ListItem(
                  title: Text(l.autoUpdate),
                  trailing: Switch(
                    value: _autoUpdate,
                    onChanged: (value) => setState(() => _autoUpdate = value),
                  ),
                  onTap: () => setState(() => _autoUpdate = !_autoUpdate),
                ),
                if (_autoUpdate)
                  FormRow(
                    title: l.autoUpdateInterval,
                    invalid: issue?.field == _ProfileField.autoUpdateInterval,
                    trailing: FormRowTextField(
                      controller: _autoUpdateDurationController,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      onChanged: _handleChanged,
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
