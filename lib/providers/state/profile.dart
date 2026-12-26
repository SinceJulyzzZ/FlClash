part of '../state.dart';

@riverpod
ProfilesState profilesState(Ref ref) {
  final currentProfileId = ref.watch(currentProfileIdProvider);
  final profiles = ref.watch(profilesProvider);
  return ProfilesState(profiles: profiles, currentProfileId: currentProfileId);
}

@riverpod
Profile? currentProfile(Ref ref) {
  final profileId = ref.watch(currentProfileIdProvider);
  return ref.watch(
    profilesProvider.select((state) => state.getProfile(profileId)),
  );
}

@riverpod
Profile? profile(Ref ref, int? profileId) {
  return ref.watch(
    profilesProvider.select((state) => state.getProfile(profileId)),
  );
}

@riverpod
ProfileOverrides profileOverrides(Ref ref, int? profileId) {
  return ref.watch(
    patchClashConfigProvider.select(
      (state) => ProfileOverrides(
        dns: state.dns,
        dnsOverrideKeys: state.dnsOverrideKeys.intersection(
          DnsOverrideKey.normalProfileKeys,
        ),
        tun: state.tunOverride,
        tunOverrideKeys: state.tunOverrideKeys,
      ),
    ),
  );
}

@riverpod
Future<SetupState> setupState(Ref ref, int? profileId) async {
  final profile = ref.watch(profileProvider(profileId));
  final profileLastUpdateDate = profile?.lastUpdateDate?.millisecondsSinceEpoch;
  final profileType = profile?.type ?? ProfileType.file;
  final overrides = ref.watch(profileOverridesProvider(profileId));
  return SetupState(
    profileId: profileId,
    profileLastUpdateDate: profileLastUpdateDate,
    profileType: profileType,
    trustInbounds: profile?.trustInbounds ?? false,
    overrides: overrides,
    addedRules: const [],
    proxyGroups: const [],
    rules: const [],
    script: null,
  );
}
