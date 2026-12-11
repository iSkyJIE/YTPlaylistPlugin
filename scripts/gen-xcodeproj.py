#!/usr/bin/env python3
"""Generate YTPlaylistPlugin.xcodeproj/project.pbxproj.

NOTE: the project/target/product is AlohaPlugin; only the directory
and project-file names keep the legacy YTPlaylistPlugin name (the
full directory rename was dropped: uploading 100+ file deletions
through the GitHub web UI is not feasible, and the load-visible
identity — framework, binary, entry class — is fully AlohaPlugin).

The structure mirrors the proven YTDLPPlugin.xcodeproj from the Gnoix
template (same object layout, same build settings, same 24-hex id
scheme) with only names, file lists and the bundle id changed. Run
after adding/removing a source file:

    python3 scripts/gen-xcodeproj.py

and verify with:

    python3 scripts/check-project.py
"""
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

CORE_FILES = [
    "Models.swift",
    "PlaylistURLParser.swift",
    "InnerTubeClient.swift",
    "PlaylistStore.swift",
    "PlaybackQueue.swift",
    "URLSession+Compat.swift",
    "MediaResolution.swift",
    "PlaybackTimeline.swift",
    "SpotifyClient.swift",
    "MusicPlatform.swift",
    "MusicSourceErrors.swift",
    "PluginSettings.swift",
    "MusicCatalogs.swift",
    "CloudMusicChannels.swift",
    "ChannelProviders.swift",
    "SourceResolver.swift",
    "LXSourceInfo.swift",
    "LXSourceLibrary.swift",
    "MD5.swift",
    "SHA256.swift",
    "MusicMiguKuwo.swift",
    "MusicCollections.swift",
    "MusicBrowse.swift",
    "MusicCollectionCatalogs.swift",
    "NeteaseCollections.swift",
    "AppleMusicCatalog.swift",
    "FavoritesStore.swift",
    "MusicMatching.swift",
    "Database.swift",
    "MusicOwnLibraries.swift",
    "LocalFolders.swift",
    "MusicServerKeychain.swift",
    "MusicLyrics.swift",
    "MusicLyricsAppearance.swift",
    "MusicLyricsAPI.swift",
    "MusicLyricsChoice.swift",
    "MusicProber.swift",
    "MusicProbe.swift",
    "MusicSourceHealth.swift",
    "MusicExtensions.swift",
    "PlaybackHistory.swift",
    "DownloadsStore.swift",
    "DownloadQueue.swift",
    "DownloadResume.swift",
    "DownloadStorageUsage.swift",
    "HLSPlaylist.swift",
    "ZipArchive.swift",
    "MusicHomeSections.swift",
    "PlaybackStartWatch.swift",
    "CoverImageCache.swift",
    "MusicServers.swift",
    "MusicServerLibrary.swift",
    "MusicLocalLibrary.swift",
    "MusicPlaylistImport.swift",
    "MusicPlaylistReaders.swift",
    "MusicPlaylistMatching.swift",
    "MusicSound.swift",
    "MusicLevelling.swift",
    "LookupDatabase.swift",
    "MusicLikedLibrary.swift",
]
PLUGIN_FILES = [
    "AlohaPluginEntry.swift",
    "AlohaModule.swift",
    "AlohaHomeView.swift",
    "PlayerViewModel.swift",
    "Localization.swift",
    "NowPlayingView.swift",
    "VideoPlayerView.swift",
    "PluginSettingsStore.swift",
    "CloudMusicSubscription.swift",
    "SettingsView.swift",
    "MusicSearchView.swift",
    "LXHostAPI.swift",
    "JSCSourceRuntime.swift",
    "LXMusicProvider.swift",
    "LXSourceLibraryStore.swift",
    "MusicProbeInspector.swift",
    "LXSourcesView.swift",
    "MusicBrowseView.swift",
    "MusicCollectionView.swift",
    "MusicArtistView.swift",
    "AppleMusicAlbumView.swift",
    "FavoritesView.swift",
    "ExtHostAPI.swift",
    "ExtRuntime.swift",
    "ExtLXBridge.swift",
    "ExtProvider.swift",
    "ExtLibraryStore.swift",
    "ExtSourcesView.swift",
    "LyricsView.swift",
    "LyricsAppearanceView.swift",
    "LyricsPickerView.swift",
    "SavedCoverImage.swift",
    "RecentSearches.swift",
    "MusicDownloadsView.swift",
    "MusicPlayerSkins.swift",
    "GlassKit.swift",
    "LiveScene.swift",
    "TurntableStage.swift",
    "ColorThemes.swift",
    "CachedCoverImage.swift",
    "MusicPlaylistImportView.swift",
    "MusicServerViews.swift",
    "MusicLocalViews.swift",
    "MusicOwnQA.swift",
    "MusicOwnViews.swift",
    "MusicOwnSettings.swift",
    "MusicSongPicker.swift",
    "MusicPlaylistArtwork.swift",
    "MusicPlaylistPrompt.swift",
    "HeroDots.swift",
    "LiquidGlass.swift",
    "MusicAudioTap.swift",
    "MusicLevellingMedia.swift",
    "MusicSoundController.swift",
    "MusicSoundView.swift",
    "MusicFloatingLyrics.swift",
    "MusicLikedArtistsView.swift",
]

# File-reference ids (3000... series) and build-file ids (2000... series).
# (1.0.93) The old scheme gave core and plugin their own two-hex
# ranges that grew toward each other — core 60.. upward, plugin 40..
# upward — and the 41st plugin file (the five Wave 3 view files) met
# the core range at 0x60: a duplicate id makes Xcode silently drop a
# file from the build (see below), so the scheme changed instead of
# the ranges moving again. Ids are now three hex digits (21-char
# prefix + %03X, still 24 chars): core 0x100 + index, plugin
# 0x800 + index, loose resources 0xC00 + index. The three bands
# can never meet (2048 slots each), and appending a file never
# renumbers an existing one. The fixed template ids (0x00D,
# 0x020..0x024) sit below all three bands and are untouched.
#
# History: the original 9 core files kept ids 01..09 and the
# original 7 plugin files 0B..11; core's extended range used to be
# 30.., which only holds 16 files (30..3F). The 17th added core file
# (index 25, FavoritesStore.swift) spilled into 40 and collided with
# plugin index 7 (PluginSettingsStore.swift), so Xcode silently
# skipped the duplicate build file and CI failed with "cannot find
# 'Favorites' in scope" (Build #87). The generator now asserts all
# ids are unique.
def core_id(i):
    return 0x100 + i

def plugin_id(i):
    return 0x800 + i

core_refs = {f: "300000000000000000000%03X" % core_id(i) for i, f in enumerate(CORE_FILES)}
plugin_refs = {f: "300000000000000000000%03X" % plugin_id(i) for i, f in enumerate(PLUGIN_FILES)}
core_builds = {f: "200000000000000000000%03X" % core_id(i) for i, f in enumerate(CORE_FILES)}
plugin_builds = {f: "200000000000000000000%03X" % plugin_id(i) for i, f in enumerate(PLUGIN_FILES)}
KIT_REF = "300000000000000000000020"
KIT_BUILD = "200000000000000000000020"
STRINGS_VARIANT = "300000000000000000000021"
STRINGS_ZH = "300000000000000000000022"
STRINGS_EN = "300000000000000000000023"
PLIST_REF = "300000000000000000000024"

# Loose Resources bundled into the framework (1.0.27): the studio
# turntable's Figma layers and the 3D stage model. They were
# hand-added to the pbxproj in 1.0.27 and the generator never knew
# them — regenerating silently dropped them from the framework, so
# the turntable stage rendered nothing. They live here now.
# (1.0.87) Their ids moved from 080..085 to 0C0..0C5: the core
# extended range (60..) reached 0x80 with the 42nd core file and
# collided with them. (1.0.93) Under the three-hex scheme they are
# 0xC00..0xC06; the core band (0x100..) and plugin band (0x800..)
# can never reach them.
RESOURCE_FILES = [
    ("VinylBase.png", "image.png"),
    ("VinylArm.png", "image.png"),
    ("VinylOverlay.png", "image.png"),
    ("VinylSpindle.png", "image.png"),
    ("VinylNoise.png", "image.png"),
    ("turntable.glb", "file"),
    ("turntable-walnut.glb", "file"),
]
RESOURCE_IDS = ["300000000000000000000%03X" % (0xC00 + i) for i in range(len(RESOURCE_FILES))]
RESOURCE_BUILDS = ["200000000000000000000%03X" % (0xC00 + i) for i in range(len(RESOURCE_FILES))]

# The sound engine's C kernel (1.0.106): Yingxia's
# `MusicSound.c/.h`, in Sources/AlohaSoundC with a clang module
# map in include/ so Swift can `import AlohaSoundC` in this one
# target (HEADER_SEARCH_PATHS + SWIFT_INCLUDE_PATHS below point
# at include/). The .c compiles in Sources; the header and the
# module map are file references only. Ids in the 0x400 band,
# clear of core (0x100), plugin (0x800) and resources (0xC00).
C_FILES = [
    ("MusicSound.c", "sourcecode.c.c", True),
    ("MusicSound.h", "sourcecode.c.h", False),
    ("module.modulemap", "text", False),
]
C_IDS = ["300000000000000000000%03X" % (0x400 + i) for i in range(len(C_FILES))]
C_BUILDS = ["200000000000000000000%03X" % (0x400 + i) for i in range(len(C_FILES))]

# Every generated id must be unique and exactly 24 hex chars: a
# duplicate makes Xcode silently drop a file from the build (see the
# 30../40.. collision above), and an overflowed id corrupts the
# project. Fail loudly here instead of in CI.
_all_ids = (
    list(core_refs.values()) + list(plugin_refs.values())
    + list(core_builds.values()) + list(plugin_builds.values())
    + [KIT_REF, KIT_BUILD, STRINGS_VARIANT, STRINGS_ZH, STRINGS_EN, PLIST_REF]
    + RESOURCE_IDS + RESOURCE_BUILDS + C_IDS + C_BUILDS
)
assert len(_all_ids) == len(set(_all_ids)), \
    "duplicate xcodeproj id: %s" % sorted({i for i in _all_ids if _all_ids.count(i) > 1})
assert all(len(i) == 24 for i in _all_ids), "xcodeproj id is not 24 hex chars"
FRAMEWORK_PRODUCT = "10000000000000000000000D"

ALL_SWIFT = CORE_FILES + PLUGIN_FILES


def ref(f):
    return core_refs.get(f) or plugin_refs[f]


def build(f):
    return core_builds.get(f) or plugin_builds[f]


def path_of(f):
    return '"URLSession+Compat.swift"' if f == "URLSession+Compat.swift" else f


build_files = "\n".join(
    "\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };"
    % (build(f), f, ref(f), f) for f in ALL_SWIFT)
build_files += (
    "\n\t\t%s /* GnoixPluginKit.framework in Frameworks */ = {isa = PBXBuildFile; fileRef = %s /* GnoixPluginKit.framework */; };"
    % (KIT_BUILD, KIT_REF))
build_files += (
    "\n\t\t%s /* Localizable.strings in Resources */ = {isa = PBXBuildFile; fileRef = %s /* Localizable.strings */; };"
    % ("200000000000000000000021", STRINGS_VARIANT))
build_files += "\n" + "\n".join(
    "\t\t%s /* %s in Resources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };"
    % (RESOURCE_BUILDS[i], name, RESOURCE_IDS[i], name) for i, (name, _) in enumerate(RESOURCE_FILES))
build_files += "\n" + "\n".join(
    "\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };"
    % (C_BUILDS[i], name, C_IDS[i], name) for i, (name, _, compiled) in enumerate(C_FILES) if compiled)

file_refs = "\n".join(
    "\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = %s; sourceTree = \"<group>\"; };"
    % (ref(f), f, path_of(f)) for f in ALL_SWIFT)
file_refs += (
    "\n\t\t%s /* zh-Hans */ = {isa = PBXFileReference; lastKnownFileType = text.plist.strings; name = \"zh-Hans\"; path = \"zh-Hans.lproj/Localizable.strings\"; sourceTree = \"<group>\"; };"
    % STRINGS_ZH)
file_refs += (
    "\n\t\t%s /* en */ = {isa = PBXFileReference; lastKnownFileType = text.plist.strings; name = en; path = \"en.lproj/Localizable.strings\"; sourceTree = \"<group>\"; };"
    % STRINGS_EN)
file_refs += (
    "\n\t\t%s /* GnoixPluginKit.framework */ = {isa = PBXFileReference; lastKnownFileType = wrapper.framework; name = GnoixPluginKit.framework; path = \"$(GNOIX_PATH)/GnoixPluginKit.framework\"; sourceTree = SOURCE_ROOT; };"
    % KIT_REF)
file_refs += (
    "\n\t\t%s /* GnoixPlugin-Info.plist */ = {isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = \"GnoixPlugin-Info.plist\"; sourceTree = \"<group>\"; };"
    % PLIST_REF)
file_refs += "\n" + "\n".join(
    "\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = %s; path = %s; sourceTree = \"<group>\"; };"
    % (RESOURCE_IDS[i], name, kind, name) for i, (name, kind) in enumerate(RESOURCE_FILES))
file_refs += "\n" + "\n".join(
    "\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = %s; path = \"%s\"; sourceTree = \"<group>\"; };"
    % (C_IDS[i], name, kind, name if compiled else "include/" + name)
    for i, (name, kind, compiled) in enumerate(C_FILES))

# NOTE: items carry NO trailing comma — ",\n".join() supplies the
# separators. A trailing comma here produced `,,` between items, which
# is an empty array element and makes xcodebuild reject the whole
# project as corrupt ("cannot be parsed", CI run 47773729733).
core_children = ",\n".join(
    "\t\t\t\t%s /* %s */" % (ref(f), f) for f in CORE_FILES)
plugin_children = ",\n".join(
    "\t\t\t\t%s /* %s */" % (ref(f), f) for f in PLUGIN_FILES)
c_children = ",\n".join(
    "\t\t\t\t%s /* %s */" % (C_IDS[i], name) for i, (name, _, _) in enumerate(C_FILES))
sources_files = ",\n".join(
    ["\t\t\t\t%s /* %s in Sources */" % (build(f), f) for f in ALL_SWIFT] +
    ["\t\t\t\t%s /* %s in Sources */" % (C_BUILDS[i], name)
     for i, (name, _, compiled) in enumerate(C_FILES) if compiled])

# The Resources group children and the Resources build phase
# files: the strings variant first, then the six loose resources.
# The first item carries no leading tabs here — the template
# supplies them — the rest do.
resources_group_children = ",\n".join(
    ["%s /* Localizable.strings */" % STRINGS_VARIANT] +
    ["\t\t\t\t%s /* %s */" % (RESOURCE_IDS[i], name) for i, (name, _) in enumerate(RESOURCE_FILES)])
resources_phase_files = ",\n".join(
    ["200000000000000000000021 /* Localizable.strings in Resources */"] +
    ["\t\t\t\t%s /* %s in Resources */" % (RESOURCE_BUILDS[i], name) for i, (name, _) in enumerate(RESOURCE_FILES)])

pbxproj = """// !$*UTF8*$!
{
\tarchiveVersion = 1;
\tclasses = {
\t};
\tobjectVersion = 56;
\tobjects = {

/* Begin PBXBuildFile section */
%s
/* End PBXBuildFile section */

/* Begin PBXFileReference section */
\t\t%s /* AlohaPlugin.framework */ = {isa = PBXFileReference; explicitFileType = wrapper.framework; includeInIndex = 0; path = AlohaPlugin.framework; sourceTree = BUILT_PRODUCTS_DIR; };
%s
/* End PBXFileReference section */

/* Begin PBXFrameworksBuildPhase section */
\t\t100000000000000000000004 /* Frameworks */ = {
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t%s /* GnoixPluginKit.framework in Frameworks */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
\t\t100000000000000000000006 = {
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t100000000000000000000007 /* Sources */,
\t\t\t\t10000000000000000000000A /* Resources */,
\t\t\t\t10000000000000000000000B /* Frameworks */,
\t\t\t\t10000000000000000000000C /* Products */,
\t\t\t\t%s /* GnoixPlugin-Info.plist */,
\t\t\t);
\t\t\tsourceTree = "<group>";
\t\t};
\t\t100000000000000000000007 /* Sources */ = {
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t100000000000000000000008 /* AlohaCore */,
\t\t\t\t100000000000000000000009 /* AlohaPlugin */,
\t\t\t\t10000000000000000000000F /* AlohaSoundC */,
\t\t\t);
\t\t\tpath = Sources;
\t\t\tsourceTree = "<group>";
\t\t};
\t\t100000000000000000000008 /* AlohaCore */ = {
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
%s
\t\t\t);
\t\t\tpath = YTPlaylistCore;
\t\t\tsourceTree = "<group>";
\t\t};
\t\t100000000000000000000009 /* AlohaPlugin */ = {
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
%s
\t\t\t);
\t\t\tpath = YTPlaylistPlugin;
\t\t\tsourceTree = "<group>";
\t\t};
\t\t10000000000000000000000F /* AlohaSoundC */ = {
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
%s
\t\t\t);
\t\t\tpath = AlohaSoundC;
\t\t\tsourceTree = "<group>";
\t\t};
\t\t10000000000000000000000A /* Resources */ = {
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t%s,
\t\t\t);
\t\t\tpath = Resources;
\t\t\tsourceTree = "<group>";
\t\t};
\t\t10000000000000000000000B /* Frameworks */ = {
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t%s /* GnoixPluginKit.framework */,
\t\t\t);
\t\t\tname = Frameworks;
\t\t\tsourceTree = "<group>";
\t\t};
\t\t10000000000000000000000C /* Products */ = {
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t%s /* AlohaPlugin.framework */,
\t\t\t);
\t\t\tname = Products;
\t\t\tsourceTree = "<group>";
\t\t};
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
\t\t100000000000000000000002 /* AlohaPlugin */ = {
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = 100000000000000000000011 /* Build configuration list for PBXNativeTarget "AlohaPlugin" */;
\t\t\tbuildPhases = (
\t\t\t\t100000000000000000000003 /* Sources */,
\t\t\t\t100000000000000000000004 /* Frameworks */,
\t\t\t\t100000000000000000000005 /* Resources */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t);
\t\t\tname = AlohaPlugin;
\t\t\tproductName = AlohaPlugin;
\t\t\tproductReference = %s /* AlohaPlugin.framework */;
\t\t\tproductType = "com.apple.product-type.framework";
\t\t};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
\t\t100000000000000000000001 /* Project object */ = {
\t\t\tisa = PBXProject;
\t\t\tattributes = {
\t\t\t\tBuildIndependentTargetsInParallel = 1;
\t\t\t\tLastUpgradeCheck = 1500;
\t\t\t\tTargetAttributes = {
\t\t\t\t\t100000000000000000000002 /* AlohaPlugin */ = {
\t\t\t\t\t\tCreatedOnToolsVersion = 15.0;
\t\t\t\t\t};
\t\t\t\t};
\t\t\t};
\t\t\tbuildConfigurationList = 100000000000000000000010 /* Build configuration list for PBXProject "AlohaPlugin" */;
\t\t\tcompatibilityVersion = "Xcode 14.0";
\t\t\tdevelopmentRegion = zh-Hans;
\t\t\thasScannedForEncodings = 0;
\t\t\tknownRegions = (
\t\t\t\ten,
\t\t\t\tzh-Hans,
\t\t\t\tBase,
\t\t\t);
\t\t\tmainGroup = 100000000000000000000006;
\t\t\tproductRefGroup = 10000000000000000000000C /* Products */;
\t\t\tprojectDirPath = "";
\t\t\tprojectRoot = "";
\t\t\ttargets = (
\t\t\t\t100000000000000000000002 /* AlohaPlugin */,
\t\t\t);
\t\t};
/* End PBXProject section */

/* Begin PBXResourcesBuildPhase section */
\t\t100000000000000000000005 /* Resources */ = {
\t\t\tisa = PBXResourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t%s,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t};
/* End PBXResourcesBuildPhase section */

/* Begin PBXSourcesBuildPhase section */
\t\t100000000000000000000003 /* Sources */ = {
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
%s
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t};
/* End PBXSourcesBuildPhase section */

/* Begin PBXVariantGroup section */
\t\t%s /* Localizable.strings */ = {
\t\t\tisa = PBXVariantGroup;
\t\t\tchildren = (
\t\t\t\t%s /* zh-Hans */,
\t\t\t\t%s /* en */,
\t\t\t);
\t\t\tname = Localizable.strings;
\t\t\tsourceTree = "<group>";
\t\t};
/* End PBXVariantGroup section */

/* Begin XCBuildConfiguration section */
\t\t100000000000000000000012 /* Debug */ = {
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tCURRENT_PROJECT_VERSION = 1;
\t\t\t\tDEVELOPMENT_TEAM = "";
\t\t\t\t// Directory containing a built GnoixPluginKit.framework.
\t\t\t\t// Override on the command line: GNOIX_PATH=/path/to/dir
\t\t\t\tGNOIX_PATH = "$(SRCROOT)/../Gnoix";
\t\t\t\tMARKETING_VERSION = 1.0.0;
\t\t\t\tSWIFT_VERSION = 5.0;
\t\t\t};
\t\t\tname = Debug;
\t\t};
\t\t100000000000000000000013 /* Release */ = {
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tCURRENT_PROJECT_VERSION = 1;
\t\t\t\tDEVELOPMENT_TEAM = "";
\t\t\t\t// Directory containing a built GnoixPluginKit.framework.
\t\t\t\t// Override on the command line: GNOIX_PATH=/path/to/dir
\t\t\t\tGNOIX_PATH = "$(SRCROOT)/../Gnoix";
\t\t\t\tMARKETING_VERSION = 1.0.0;
\t\t\t\tSWIFT_VERSION = 5.0;
\t\t\t};
\t\t\tname = Release;
\t\t};
\t\t100000000000000000000014 /* Debug */ = {
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {
\t\t\t\tCODE_SIGN_IDENTITY = "";
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tDEBUG_INFORMATION_FORMAT = dwarf;
\t\t\t\tDEFINES_MODULE = YES;
\t\t\t\tDYLIB_COMPATIBILITY_VERSION = 1;
\t\t\t\tDYLIB_CURRENT_VERSION = 1;
\t\t\t\tDYLIB_INSTALL_NAME_BASE = "@rpath";
\t\t\t\t// Kingfisher is a GnoixPluginKit dependency; Xcode 26
\t\t\t\t// puts its framework in a Kingfisher/ subfolder of the
\t\t\t\t// products dir, and Swift 6.2's dependency scanner
\t\t\t\t// refuses to build without it on the search path
\t\t\t\t// ("unable to resolve module dependency:
\t\t\t\t// 'Kingfisher'"). A missing dir is ignored, so this
\t\t\t\t// stays harmless on older Xcodes.
\t\t\t\tFRAMEWORK_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"$(GNOIX_PATH)",
\t\t\t\t\t"$(GNOIX_PATH)/Kingfisher",
\t\t\t\t);
\t\t\t\tHEADER_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"$(SRCROOT)/Sources/AlohaSoundC/include",
\t\t\t\t);
\t\t\t\tINFOPLIST_FILE = "GnoixPlugin-Info.plist";
\t\t\t\tINSTALL_PATH = "$(LOCAL_LIBRARY_DIR)/Frameworks";
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"@executable_path/Frameworks",
\t\t\t\t\t"@loader_path/Frameworks",
\t\t\t\t);
\t\t\t\tMACH_O_TYPE = mh_dylib;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.gnoix.plugin.aloha;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSWIFT_INCLUDE_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"$(SRCROOT)/Sources/AlohaSoundC/include",
\t\t\t\t);
\t\t\t\tSKIP_INSTALL = YES;
\t\t\t\tSUPPORTS_MACCATALYST = NO;
\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = "-Onone";
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t};
\t\t\tname = Debug;
\t\t};
\t\t100000000000000000000015 /* Release */ = {
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {
\t\t\t\tCODE_SIGN_IDENTITY = "";
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tDEBUG_INFORMATION_FORMAT = "dwarf-with-dsym";
\t\t\t\tDEFINES_MODULE = YES;
\t\t\t\tDYLIB_COMPATIBILITY_VERSION = 1;
\t\t\t\tDYLIB_CURRENT_VERSION = 1;
\t\t\t\tDYLIB_INSTALL_NAME_BASE = "@rpath";
\t\t\t\t// Kingfisher is a GnoixPluginKit dependency; Xcode 26
\t\t\t\t// puts its framework in a Kingfisher/ subfolder of the
\t\t\t\t// products dir, and Swift 6.2's dependency scanner
\t\t\t\t// refuses to build without it on the search path
\t\t\t\t// ("unable to resolve module dependency:
\t\t\t\t// 'Kingfisher'"). A missing dir is ignored, so this
\t\t\t\t// stays harmless on older Xcodes.
\t\t\t\tFRAMEWORK_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"$(GNOIX_PATH)",
\t\t\t\t\t"$(GNOIX_PATH)/Kingfisher",
\t\t\t\t);
\t\t\t\tHEADER_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"$(SRCROOT)/Sources/AlohaSoundC/include",
\t\t\t\t);
\t\t\t\tINFOPLIST_FILE = "GnoixPlugin-Info.plist";
\t\t\t\tINFOPLIST_KEY_NSHumanReadableCopyright = "";
\t\t\t\tINSTALL_PATH = "$(LOCAL_LIBRARY_DIR)/Frameworks";
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"@executable_path/Frameworks",
\t\t\t\t\t"@loader_path/Frameworks",
\t\t\t\t);
\t\t\t\tMACH_O_TYPE = mh_dylib;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.gnoix.plugin.aloha;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSWIFT_INCLUDE_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"$(SRCROOT)/Sources/AlohaSoundC/include",
\t\t\t\t);
\t\t\t\tSKIP_INSTALL = YES;
\t\t\t\tSUPPORTS_MACCATALYST = NO;
\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = "-O";
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t};
\t\t\tname = Release;
\t\t};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
\t\t100000000000000000000010 /* Build configuration list for PBXProject "AlohaPlugin" */ = {
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t100000000000000000000012 /* Debug */,
\t\t\t\t100000000000000000000013 /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t};
\t\t100000000000000000000011 /* Build configuration list for PBXNativeTarget "AlohaPlugin" */ = {
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t100000000000000000000014 /* Debug */,
\t\t\t\t100000000000000000000015 /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t};
/* End XCConfigurationList section */
\t};
\trootObject = 100000000000000000000001 /* Project object */;
}
""" % (
    build_files,
    FRAMEWORK_PRODUCT,
    file_refs,
    KIT_BUILD,
    PLIST_REF,
    core_children,
    plugin_children,
    c_children,
    resources_group_children,
    KIT_REF,
    FRAMEWORK_PRODUCT,
    FRAMEWORK_PRODUCT,
    resources_phase_files,
    sources_files,
    STRINGS_VARIANT,
    STRINGS_ZH,
    STRINGS_EN,
)

out = os.path.join(ROOT, "YTPlaylistPlugin.xcodeproj", "project.pbxproj")
with open(out, "w") as f:
    f.write(pbxproj)
print("wrote", out, len(pbxproj), "bytes")
