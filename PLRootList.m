#import "PLRootList.h"
#import "PLSwiftMeta.h"
#import "PLHeap.h"
#import "PLSearchIndex.h"
#import <UIKit/UIKit.h>
#import <roothide.h>
#import "prefs.h"

// Present at runtime but absent from the headers theos ships, so they are declared here rather
// than reached for through performSelector.
@interface PSListController (PLResolution)
- (PSViewController *)controllerForSpecifier:(PSSpecifier *)specifier;
@end

@interface PSViewController (PLParenting)
- (void)setRootController:(id)controller;
- (void)setParentController:(id)controller;
@end

// A pane for an entry that is a control rather than a link, used where the inline switch row
// cannot be built.
//
// It also has to exist for such a row to be safe to tap at all: libprefs gives every non-bundle
// entry a PLCustomListController (see -specifiersFromEntry:... in prefs.xm), which only entries
// that open a page ever reached. Asked to open a switch entry it re-reads that entry's plist for
// an `items` array a PreferenceLoader entry does not have, and Settings goes down with it.
@interface PLEntryPaneController : PSListController
- (void)setPaneSpecifiers:(NSArray *)specifiers;
@end

#import <dlfcn.h>
#import <substrate.h>
#import <ptrauth.h>
#import <objc/runtime.h>
#import <objc/message.h>

#define DEBUG_TAG "PreferenceLoader"
#import "debug.h"

// DEBUG builds only. NSLog is not reachable from a shell on the device, so lines are also
// appended to a file. /var/mobile is identical on rootful, rootless and roothide, so the path
// carries no package-scheme prefix; the directory has to exist and be writable before first
// launch, because Preferences' sandbox will not create it.
#if DEBUG
static void PLRootLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void PLRootLog(NSString *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    NSString *body = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);
    NSLog(@"PreferenceLoader! %@", body);

    NSString *path = @"/var/mobile/pl/rootlist.log";
    NSData *data = [[body stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!fh) {
        [[NSFileManager defaultManager] createFileAtPath:path contents:data attributes:nil];
        [body release];
        return;
    }
    [fh seekToEndOfFile];
    [fh writeData:data];
    [fh closeFile];
    [body release];
}
#else
#define PLRootLog(...)
#endif

// The names the root list goes by. The leading digits of a mangled name (written without its "$s"
// prefix) are identifier lengths, so a rename in a future release makes the lookup fail outright
// rather than resolve to something else.
//
// iOS 27 moved the list's models out of SettingsApp into the SettingsHost framework, where they are
// generic over the app's identifier enums, and renamed some fields on the way. What they are made
// of is otherwise the same, so one set of code serves both and only the names differ.
typedef struct {
    BOOL sidebar;                // the iOS 27 list

    const char *listClass;       // the object holding the list
    const char *snapshotField;   // the property of it holding the snapshot

    const char *sectionModel;
    const char *itemModel;
    const char *sectionID;
    const char *itemID;
    const char *viewType;
    const char *linkModel;
    const char *toggleModel;
    const char *toggleState;
    const char *icon;            // what a row's icon field holds
    const char *iconType;        // the enum saying where the image comes from
    const char *snapshot;
    const char *selection;       // the class holding the selection, where it is one of its own

    const char *viewTypeField;   // on the item model
    const char *linkCase;        // of the view type
    const char *titleField;      // on the link and toggle models

    const char *listDelegate;    // part of the collection view delegate's class name
} PLRootNames;

static const PLRootNames kPLPrimaryNames = {
    .sidebar       = NO,
    .listClass     = "_TtC11SettingsApp24PrimarySettingsListModel",
    .snapshotField = "_cachedDataModel",
    .sectionModel  = "11SettingsApp31PrimarySettingsListSectionModelV",
    .itemModel     = "11SettingsApp28PrimarySettingsListItemModelV",
    .sectionID     = "11SettingsApp36PrimarySettingsListSectionIdentifierO",
    .itemID        = "11SettingsApp33PrimarySettingsListItemIdentifierO",
    .viewType      = "11SettingsApp31PrimarySettingsListItemViewTypeO",
    .linkModel     = "11SettingsApp28PrimarySettingsListLinkModelV",
    .toggleModel   = "11SettingsApp30PrimarySettingsListToggleModelV",
    .toggleState   = "11SettingsApp30PrimarySettingsListToggleStateC",
    // The icon type is the first thing in the icon and the only part written here.
    .icon          = "11SettingsApp4IconV8IconTypeO",
    .iconType      = "11SettingsApp4IconV8IconTypeO",
    .snapshot      = "11SettingsApp36PrimarySettingsListDataModelSnapshotV",
    .selection     = NULL,
    .viewTypeField = "viewType",
    .linkCase      = "link",
    .titleField    = "primaryText",
    .listDelegate  = "PrimarySettingsListItemIdentifier",
};

#define PL_SIDEBAR_SECTION_ID "11SettingsApp36SettingsSidebarListSectionIdentifierO"
#define PL_SIDEBAR_ITEM_ID    "11SettingsApp33SettingsSidebarListItemIdentifierO"

static const PLRootNames kPLSidebarNames = {
    .sidebar       = YES,
    .listClass     = "_TtC11SettingsApp24SettingsSidebarListState",
    .snapshotField = "_cachedSnapshot",
    .sectionModel  = "12SettingsHost24SettingsListSectionModelVy" PL_SIDEBAR_SECTION_ID PL_SIDEBAR_ITEM_ID "G",
    .itemModel     = "12SettingsHost21SettingsListItemModelVy" PL_SIDEBAR_ITEM_ID "G",
    .sectionID     = PL_SIDEBAR_SECTION_ID,
    .itemID        = PL_SIDEBAR_ITEM_ID,
    .viewType      = "12SettingsHost24SettingsListItemViewTypeO",
    .linkModel     = "12SettingsHost22SettingsListLabelModelV",
    .toggleModel   = "12SettingsHost23SettingsListToggleModelV",
    .toggleState   = "12SettingsHost23SettingsListToggleModelV11ToggleStateC",
    .icon          = "12SettingsHost26SettingsIconRepresentationV",
    .iconType      = "12SettingsHost26SettingsIconRepresentationV8IconTypeO",
    .snapshot      = "12SettingsHost27SettingsListContentSnapshotVy" PL_SIDEBAR_SECTION_ID PL_SIDEBAR_ITEM_ID "G",
    .selection     = "12SettingsHost26SettingsListSelectionStateCy" PL_SIDEBAR_ITEM_ID "G",
    .viewTypeField = "type",
    .linkCase      = "label",
    .titleField    = "text",
    .listDelegate  = "SettingsSidebarListItemIdentifier",
};

// Settled by which classes the app has rather than by a version number.
static const PLRootNames *PLNames(void) {
    static const PLRootNames *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        BOOL sidebar = !objc_getClass("_TtC11SettingsApp24SettingsAppSceneDelegate") &&
                       objc_getClass(kPLSidebarNames.listClass) != Nil;
        names = sidebar ? &kPLSidebarNames : &kPLPrimaryNames;
    });
    return names;
}

BOOL PLRootListUsesSidebarModel(void) {
    return PLNames()->sidebar;
}

// Tag of Icon.IconType.image(uiImage:), the first of its payload cases.
enum { kPLIconImageTag = 0 };

// The case of the view type that carries a switch. Resolved by name like every other case, because
// the positions move between releases.
static const char *const kPLToggleCase = "toggle";

// Everything needed to walk the live root list. Resolved fresh on each use: the model is rebuilt
// whenever one of its asynchronous providers reports in, so a cached snapshot pointer goes
// stale.
typedef struct {
    const void *sectionMeta;
    const void *itemMeta;
    const void *sectionIDMeta;
    const void *itemIDMeta;
    const void *viewTypeMeta;
    const void *linkMeta;
    const void *toggleMeta;
    const void *toggleStateMeta;
    const void *iconMeta;
    const void *iconTypeMeta;

    size_t sectionStride;
    size_t itemStride;

    int32_t sectionID;
    int32_t sectionHeader;
    int32_t sectionItems;
    int32_t itemID;
    int32_t itemViewType;
    int32_t linkTitle;
    int32_t linkIcon;
    int32_t iconType;       // the icon type inside an icon

    // The toggle row: the case, the model it carries, and the three stored properties of the
    // observable object that drives it. All -1 / UINT32_MAX when this release has no such row,
    // which is what sends a switch entry down the pane path instead.
    uint32_t toggleTag;
    int32_t toggleIcon;
    int32_t toggleTitle;
    int32_t toggleState;
    int32_t stateIsOn;
    int32_t stateSetIsOn;
    int32_t stateRegistrar;

    const void *snapshot;   // the section array field inside _cachedDataModel
    NSInteger sectionCount;
    int32_t snapshotOffset;
    __unsafe_unretained id model;
} PLRootContext;

// The iOS 27 list object, or nil while there is none with a snapshot in it.
//
// Looked for from launch on, earlier than on iOS 18, so an instance is taken only once it has
// content: SwiftUI may build a state object it then throws away. It is retained for the same
// reason; the one in use lives as long as the scene anyway.
static id PLFindSidebarModel(Class listClass, int32_t snapshotOffset) {
    // Every turn while the list is being put together, seldom once that has clearly not worked:
    // the walk is too expensive to repeat for as long as Settings is open.
    static NSUInteger misses = 0;
    static CFTimeInterval nextTry = 0;
    if (misses > 200 && CACurrentMediaTime() < nextTry) return nil;

    __unsafe_unretained id instances[8];
    NSUInteger found = PLHeapFindInstances(listClass, instances, 8);
    for (NSUInteger i = 0; i < found; i++) {
        if (PLSwiftArrayCount((uint8_t *)(void *)instances[i] + snapshotOffset) > 0) {
            PLRootLog(@"[resolve] sidebar list %p, one of %lu, after %lu miss(es)",
                      (void *)instances[i], (unsigned long)found, (unsigned long)misses);
            return [instances[i] retain];
        }
    }
    misses++;
    nextTry = CACurrentMediaTime() + 1.0;
    return nil;
}

// The list object last seen changing, as reported by the mutation hook. Retained.
static id gPLMutatedModel = nil;

static BOOL PLResolve(PLRootContext *ctx) {
    const PLRootNames *names = PLNames();

    // Naming the generic iOS 27 types costs too much to do on every runloop turn. Nothing but the
    // snapshot changes once the list has been found. Main thread only, like everything that
    // resolves the list.
    static PLRootContext sSidebar;
    if (names->sidebar && sSidebar.model && (!gPLMutatedModel || sSidebar.model == gPLMutatedModel)) {
        *ctx = sSidebar;
        ctx->sectionCount = PLSwiftArrayCount(ctx->snapshot);
        return ctx->sectionCount > 0;
    }

    memset(ctx, 0, sizeof(*ctx));

    ctx->sectionMeta   = PLSwiftTypeByMangledName(names->sectionModel);
    ctx->itemMeta      = PLSwiftTypeByMangledName(names->itemModel);
    ctx->sectionIDMeta = PLSwiftTypeByMangledName(names->sectionID);
    ctx->itemIDMeta    = PLSwiftTypeByMangledName(names->itemID);
    ctx->viewTypeMeta  = PLSwiftTypeByMangledName(names->viewType);
    ctx->linkMeta      = PLSwiftTypeByMangledName(names->linkModel);
    ctx->toggleMeta      = PLSwiftTypeByMangledName(names->toggleModel);
    ctx->toggleStateMeta = PLSwiftTypeByMangledName(names->toggleState);
    ctx->iconMeta        = PLSwiftTypeByMangledName(names->icon);
    ctx->iconTypeMeta    = PLSwiftTypeByMangledName(names->iconType);
    if (!ctx->sectionMeta || !ctx->itemMeta) return NO;

    ctx->sectionStride = PLSwiftTypeStride(ctx->sectionMeta);
    ctx->itemStride    = PLSwiftTypeStride(ctx->itemMeta);
    if (ctx->sectionStride == 0 || ctx->itemStride == 0) return NO;

    ctx->sectionID     = PLSwiftStructOffsetOfField(ctx->sectionMeta, "id");
    ctx->sectionHeader = PLSwiftStructOffsetOfField(ctx->sectionMeta, "headerText");
    ctx->sectionItems  = PLSwiftStructOffsetOfField(ctx->sectionMeta, "items");
    ctx->itemID        = PLSwiftStructOffsetOfField(ctx->itemMeta, "id");
    ctx->itemViewType  = PLSwiftStructOffsetOfField(ctx->itemMeta, names->viewTypeField);
    ctx->linkTitle     = ctx->linkMeta ? PLSwiftStructOffsetOfField(ctx->linkMeta, names->titleField) : -1;
    ctx->linkIcon      = ctx->linkMeta ? PLSwiftStructOffsetOfField(ctx->linkMeta, "icon") : -1;
    ctx->iconType      = !names->sidebar ? 0
        : ctx->iconMeta ? PLSwiftStructOffsetOfField(ctx->iconMeta, "iconType") : -1;
    if (ctx->sectionItems < 0 || ctx->itemViewType < 0) return NO;

    ctx->toggleTag      = ctx->viewTypeMeta ? PLSwiftEnumTagNamed(ctx->viewTypeMeta, kPLToggleCase)
                                            : UINT32_MAX;
    ctx->toggleIcon     = ctx->toggleMeta ? PLSwiftStructOffsetOfField(ctx->toggleMeta, "icon") : -1;
    ctx->toggleTitle    = ctx->toggleMeta ? PLSwiftStructOffsetOfField(ctx->toggleMeta, names->titleField) : -1;
    ctx->toggleState    = ctx->toggleMeta ? PLSwiftStructOffsetOfField(ctx->toggleMeta, "state") : -1;
    ctx->stateIsOn      = ctx->toggleStateMeta ? PLSwiftClassOffsetOfField(ctx->toggleStateMeta, "_isOn") : -1;
    ctx->stateSetIsOn   = ctx->toggleStateMeta ? PLSwiftClassOffsetOfField(ctx->toggleStateMeta, "setIsOn") : -1;
    ctx->stateRegistrar = ctx->toggleStateMeta
        ? PLSwiftClassOffsetOfField(ctx->toggleStateMeta, "_$observationRegistrar") : -1;

    Class listModel = objc_getClass(names->listClass);
    if (!listModel) return NO;
    Ivar cached = class_getInstanceVariable(listModel, names->snapshotField);
    if (!cached) return NO;
    ctx->snapshotOffset = (int32_t)ivar_getOffset(cached);

    if (names->sidebar) {
        ctx->model = gPLMutatedModel ?: PLFindSidebarModel(listModel, ctx->snapshotOffset);
        if (!ctx->model) return NO;
        ctx->snapshot = (uint8_t *)(void *)ctx->model + ctx->snapshotOffset;
        ctx->sectionCount = PLSwiftArrayCount(ctx->snapshot);
        sSidebar = *ctx;
        PLRootLog(@"[resolve] offsets: items %d, type %d, text %d, icon %d+%d; toggle tag %u state %d",
                  ctx->sectionItems, ctx->itemViewType, ctx->linkTitle, ctx->linkIcon, ctx->iconType,
                  ctx->toggleTag, ctx->toggleState);
        return ctx->sectionCount > 0;
    }

    // Walking the malloc zones is the only way to reach the model (see PLHeap.h), and far too
    // expensive to repeat, so the instance is remembered. It lives as long as the scene does,
    // and a stale one simply fails to resolve a snapshot.
    static __unsafe_unretained id sModel = nil;
    if (!sModel) {
        __unsafe_unretained id instances[8];
        if (PLHeapFindInstances(listModel, instances, 8) == 0) return NO;
        sModel = instances[0];
    }
    __unsafe_unretained id instances[1] = { sModel };

    // The snapshot's first stored property is the section array, and the Optional wrapping it
    // rides in that array pointer's spare bits, so a nil snapshot reads as a null buffer.
    ctx->model = instances[0];
    ctx->snapshot = (__bridge void *)instances[0] + ctx->snapshotOffset;
    ctx->sectionCount = PLSwiftArrayCount(ctx->snapshot);
    return ctx->sectionCount > 0;
}

#if DEBUG
void PLRootListNote(NSString *message) {
    PLRootLog(@"[note] %@", message);
}
#endif

// --- injection --------------------------------------------------------------------------

// PrimarySettingsListItemIdentifier.connectedHeadphone(identifier:) carries a String, which
// gives every injected row a distinct identity without spending one of the enum's finite empty
// cases. SwiftUI needs those identities to tell the rows apart.
static const char *const kPLIdentifierCarrierCase = "connectedHeadphone";

// PrimarySettingsListSectionIdentifier.connectedHeadphones, an ordinary section that is absent
// unless headphones are paired. The section needs an identity of its own: a copy that kept the
// template's would be a duplicate, and SwiftUI reuses the existing view for a duplicate identity
// instead of building the new one. One identity is enough for a section, so spending an empty
// case costs nothing; the cases that carry a String are "NoGroup" variants with a different
// layout.
//
// The preferred identity rather than a guaranteed one: while headphones are connected Settings
// has a section of its own under this case, and the injected copy would be the duplicate.
// PLSectionIdentityTag falls back to another unused empty case whenever it is taken.
static const char *const kPLSectionIdentityCase = "connectedHeadphones";

// Where PreferenceLoader keeps its entries, resolved at runtime rather than written down.
//
// The prefix differs per jailbreak: none on rootful, /var/jb on rootless, and a per-install
// random path under roothide, which cannot be hardcoded at all. jbroot() answers for all three --
// it is roothide's own function under that scheme, and falls back to libroot's runtime lookup
// otherwise, so one build is correct wherever it is installed.
static NSString *PLPreferencesDirectory(void) {
    return jbroot(@"/Library/PreferenceLoader/Preferences");
}

static NSString *PLPreferenceBundlesDirectory(void) {
    return jbroot(@"/Library/PreferenceBundles");
}

// The directory the entry's plist was read out of. That is the Preferences directory itself for
// an ordinary entry, and a subdirectory for a localized one -- which libprefs recognises by the
// directory not being named Preferences, and takes strings and the icon out of.
static NSString *PLEntrySourceDirectory(NSDictionary *record) {
    NSString *source = record[@"source"];
    if ([source isKindOfClass:NSString.class] && source.length) return source;
    return PLPreferencesDirectory();
}

// Marks a row as ours. Written into the carrier case's String, and read back both to resolve a
// tap and to recognise a section this tweak has already injected.
static const char *const kPLIdentityPrefix = "PLTweak:";

static NSString *PLIdentityKeyForTitle(NSString *title) {
    return [@(kPLIdentityPrefix) stringByAppendingString:title];
}

// Title -> the PreferenceLoader entry it came from. The injected row carries only a string
// identity, so this is what turns a tap back into a pane.
static NSMutableDictionary<NSString *, NSDictionary *> *PLEntriesByTitle(void) {
    static NSMutableDictionary *entries;
    static dispatch_once_t once;
    // Owned, not autoreleased: this file is compiled without ARC, so a convenience constructor
    // stored in a static dangles once the runloop turn drains.
    dispatch_once(&once, ^{ entries = [[NSMutableDictionary alloc] init]; });
    return entries;
}

// Read once per launch, not on every rebuild.
//
// Settings rebuilds its model while a push is in flight, which runs the injector again. Rebuilding
// the table there releases entry dictionaries a pane still being built is reading, and the
// specifier machinery keeps a pointer to the freed memory. The set of installed tweaks does not
// change while Settings runs, so reading it once is both correct and cheaper.
static NSArray<NSString *> *PLTweakTitles(void) {
    static NSArray *titles;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *directory = PLPreferencesDirectory();
        NSMutableArray<NSString *> *found = [NSMutableArray array];
        // Recursive, like the specifier injection in Tweak.xm. An entry shipped inside a
        // subdirectory is a localized one, and enumerating only the top level left those out of
        // the list altogether.
        for (NSString *item in [NSFileManager.defaultManager subpathsOfDirectoryAtPath:directory error:NULL]) {
            if (![item.pathExtension isEqualToString:@"plist"]) continue;
            NSString *path = [directory stringByAppendingPathComponent:item];
            // Same shape PreferenceLoader itself reads, and the same two filters it applies, so
            // the two agree both on what a tweak is and on which ones this firmware shows.
            NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:path];
            if (![plist isKindOfClass:NSDictionary.class]) continue;
            if (![PSSpecifier environmentPassesPreferenceLoaderFilter:plist[@"filter"] ?: plist[PLFilterKey]]) continue;

            NSDictionary *entry = plist[@"entry"];
            if (![entry isKindOfClass:NSDictionary.class]) continue;
            if (![PSSpecifier environmentPassesPreferenceLoaderFilter:entry[PLFilterKey]]) continue;

            NSString *label = entry[@"label"];
            if (![label isKindOfClass:NSString.class] || !label.length) continue;

            [found addObject:label];
            // The plist's own name is kept: libprefs takes it as the title argument when it
            // turns an entry into specifiers, and a bundle without an explicit label falls back
            // to it. Its directory is kept because libprefs wants that too, as the bundle the
            // entry's strings come out of, and because the icon sits beside the plist.
            PLEntriesByTitle()[label] = @{ @"entry": entry,
                                          @"name": item.lastPathComponent.stringByDeletingPathExtension,
                                          @"source": path.stringByDeletingLastPathComponent };
        }
        [found sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
        titles = [found copy];

        // Make the entries findable from Settings' search box, once per launch. The rows here are
        // keyed by title, so the title is also what the search result's URL names.
        NSMutableArray *searchEntries = [NSMutableArray array];
        for (NSString *title in titles) {
            [searchEntries addObject:@{ @"name": title, @"identifier": title }];
        }
        dispatch_async(dispatch_get_main_queue(), ^{ PLIndexEntriesForSearch(searchEntries); });
    });
    return titles;
}

// The image a PreferenceLoader entry names, looked up the way PreferenceLoader looks it up.
static UIImage *PLIconForEntry(NSDictionary *record) {
    NSDictionary *entry = record[@"entry"];
    if (![entry isKindOfClass:NSDictionary.class]) return nil;
    NSString *name = entry[@"icon"];
    NSString *bundleName = entry[@"bundle"];
    if (![name isKindOfClass:NSString.class] || !name.length) return nil;

    NSMutableArray<NSString *> *directories = [NSMutableArray array];
    if ([bundleName isKindOfClass:NSString.class] && bundleName.length) {
        [directories addObject:[PLPreferenceBundlesDirectory()
                                stringByAppendingPathComponent:
                                    [NSString stringWithFormat:@"%@.bundle", bundleName]]];
    }
    // The entry's own directory first: a localized entry ships its icon beside its plist, and
    // for every other entry this is the Preferences directory that follows anyway.
    NSString *source = PLEntrySourceDirectory(record);
    [directories addObject:source];
    if (![source isEqualToString:PLPreferencesDirectory()]) [directories addObject:PLPreferencesDirectory()];

    for (NSString *directory in directories) {
        NSString *path = [directory stringByAppendingPathComponent:name];
        UIImage *image = [UIImage imageWithContentsOfFile:path];
        if (image) return image;
        // Icons are usually shipped without the scale suffix in the entry.
        for (NSString *suffix in @[@"@3x", @"@2x"]) {
            NSString *scaled = [[[path stringByDeletingPathExtension] stringByAppendingString:suffix]
                                stringByAppendingPathExtension:path.pathExtension ?: @"png"];
            image = [UIImage imageWithContentsOfFile:scaled];
            if (image) return image;
        }
    }
    return nil;
}

// --- row icons ----------------------------------------------------------------------------
//
// An iOS 18 row icon can hold a UIImage. The iOS 27 one can only name an image: a bundle
// identifier, a file type, or an entry of a bundle's compiled asset catalog, which tweaks do not
// ship. So the row is given a bundle identifier of its own, and the hook on ISBundleIdentifierIcon
// in Tweak.xm answers for it with the image kept here.

@interface IFImage : NSObject
- (instancetype)initWithCGImage:(CGImageRef)image scale:(CGFloat)scale;
@end

static NSMutableDictionary<NSString *, id> *PLIconImages(void) {
    static NSMutableDictionary *images;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ images = [[NSMutableDictionary alloc] init]; });
    return images;
}

// Locked, because icons are not only asked for on the main thread.
id PLRootListIconForBundleIdentifier(NSString *identifier) {
    if (![identifier isKindOfClass:NSString.class] || ![identifier hasPrefix:@(kPLIdentityPrefix)]) return nil;
    NSMutableDictionary *images = PLIconImages();
    @synchronized (images) {
        return [[images[identifier] retain] autorelease];
    }
}

static BOOL PLRegisterIcon(NSString *identifier, UIImage *icon) {
    Class imageClass = objc_getClass("IFImage");
    if (![imageClass instancesRespondToSelector:@selector(initWithCGImage:scale:)] || !icon.CGImage) return NO;
    NSMutableDictionary *images = PLIconImages();
    @synchronized (images) {
        if (images[identifier]) return YES;
        IFImage *image = [[imageClass alloc] initWithCGImage:icon.CGImage scale:icon.scale];
        if (!image) return NO;
        images[identifier] = image;
        [image release];
    }
    return YES;
}

// Puts the tweak's own artwork in a row's icon. The old value owns a reference and is destroyed
// before being overwritten. Leaves the template's icon alone when anything needed is missing.
static void PLWriteIcon(PLRootContext *ctx, void *iconField, NSString *title, UIImage *icon) {
    size_t size = ctx->iconTypeMeta ? PLSwiftTypeSize(ctx->iconTypeMeta) : 0;
    if (!icon || size == 0 || ctx->iconType < 0) return;
    void *field = (uint8_t *)iconField + ctx->iconType;

    if (!PLNames()->sidebar) {
        PLSwiftValueDestroy(field, ctx->iconTypeMeta);
        memset(field, 0, size);
        // Retained by hand, because the field is written as raw memory.
        *(void **)field = (void *)[icon retain];
        PLSwiftEnumInject(field, kPLIconImageTag, ctx->iconTypeMeta);
        return;
    }

    // bundleIcon(bundleIdentifier: String)
    uint32_t tag = PLSwiftEnumTagNamed(ctx->iconTypeMeta, "bundleIcon");
    NSString *identifier = PLIdentityKeyForTitle(title);
    if (tag == UINT32_MAX || size < 2 * sizeof(void *) || !PLRegisterIcon(identifier, icon)) return;
    PLSwiftValueDestroy(field, ctx->iconTypeMeta);
    memset(field, 0, size);
    PLSwiftStringInitialize(identifier.UTF8String, field);
    PLSwiftEnumInject(field, tag, ctx->iconTypeMeta);
}

// --- inline switch rows ---------------------------------------------------------------------
//
// An entry whose cell is a PSSwitchCell is the tweak's switch itself, not a link to a page. The
// SwiftUI list has a row shape for that -- the toggle case of PrimarySettingsListItemViewType,
// carrying a PrimarySettingsListToggleModel -- so the entry becomes one of those.
//
// The model's `state` is an @Observable class holding the value and a closure to run when the
// switch is flipped. SettingsApp ships without Swift symbols for it, so the object is allocated
// and its stored properties written individually; PLSwiftToggle.swift builds the two that have no
// C representation.
//
// Every step is conditional on the metadata resolving. Where it does not, the entry falls back to
// the link row and the pane behind it.

// Read from the plist rather than from a specifier: the injection runs at launch, and building
// specifiers for every installed tweak then is what the entry cache exists to avoid.
static BOOL PLEntryIsInlineSwitch(NSDictionary *entry) {
    if (![entry isKindOfClass:NSDictionary.class]) return NO;
    // A bundle is a page whatever cell the row is drawn with.
    if (entry[@"bundle"]) return NO;
    NSString *cell = entry[@"cell"];
    if (![cell isKindOfClass:NSString.class] || ![cell isEqualToString:@"PSSwitchCell"]) return NO;
    // Without a domain and a key there is nothing to read or write.
    return [entry[@"defaults"] isKindOfClass:NSString.class] &&
           [entry[@"key"] isKindOfClass:NSString.class];
}

// Read as Preferences reads it for a PSSwitchCell: from the entry's defaults domain, falling back
// to the default the entry states.
static BOOL PLEntrySwitchValue(NSDictionary *entry) {
    CFPropertyListRef value = CFPreferencesCopyAppValue((CFStringRef)entry[@"key"],
                                                        (CFStringRef)entry[@"defaults"]);
    if (!value) return [entry[@"default"] boolValue];
    // Numbers and booleans both, because both are written in practice.
    BOOL result = [(id)value respondsToSelector:@selector(boolValue)] ? [(id)value boolValue] : NO;
    CFRelease(value);
    return result;
}

// Write, then post the notification the tweak is listening for -- the same sequence
// -[PSViewController setPreferenceValue:specifier:] performs.
static void PLEntrySetSwitchValue(NSDictionary *entry, BOOL value) {
    CFPreferencesSetAppValue((CFStringRef)entry[@"key"],
                             value ? kCFBooleanTrue : kCFBooleanFalse,
                             (CFStringRef)entry[@"defaults"]);
    CFPreferencesAppSynchronize((CFStringRef)entry[@"defaults"]);

    NSString *notification = entry[@"PostNotification"];
    if ([notification isKindOfClass:NSString.class] && notification.length) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             (CFStringRef)notification, NULL, NULL, YES);
    }
}

// Handed to the closure in a row's state object so it knows which entry was flipped. The state
// pointer is unowned; the row's model owns the object.
@interface PLToggleBinding : NSObject
@property (nonatomic, retain) NSDictionary *entry;
@property (nonatomic, assign) void *state;
@end
@implementation PLToggleBinding
@end

// One binding per row, kept for the life of the process: every model rebuild needs a new state
// object, but a closure from an earlier rebuild must stay callable until its row is released.
static PLToggleBinding *PLBindingForTitle(NSString *title, NSDictionary *entry) {
    static NSMutableDictionary<NSString *, PLToggleBinding *> *bindings;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ bindings = [[NSMutableDictionary alloc] init]; });

    PLToggleBinding *binding = bindings[title];
    if (!binding) {
        binding = [[[PLToggleBinding alloc] init] autorelease];
        binding.entry = entry;
        bindings[title] = binding;
    }
    return binding;
}

// Remembered when the object is built so the callback, which runs inside SwiftUI's update, does
// not have to resolve the model again.
static int32_t gPLStateIsOnOffset = -1;

static void PLToggleChanged(const void *token, BOOL value) {
    PLToggleBinding *binding = (PLToggleBinding *)token;
    if (![binding isKindOfClass:PLToggleBinding.class]) return;

    PLEntrySetSwitchValue(binding.entry, value);

    // Nothing else writes the value back, so without this the row springs back under the finger.
    if (binding.state && gPLStateIsOnOffset >= 0) {
        *((uint8_t *)binding.state + gPLStateIsOnOffset) = value ? 1 : 0;
    }
}

// Whether a closure built here is signed the way Settings authenticates the field it goes into.
//
// Checked rather than assumed, because a mismatch is not a crash: an unauthenticated pointer is
// poisoned rather than rejected, the branch lands outside the address space, and Settings spins
// there until the watchdog kills it -- and only when someone flips the switch, long after the
// injection that caused it.
//
// The two pointers address different code, so their signatures cannot be compared directly.
// Instead the discriminator that authenticates a probe built here is recovered by search, and
// Apple's own switch (Airplane Mode) has to authenticate under the same one. Sixteen bits is
// small enough to search, and a wrong candidate merely yields a wrong pointer.
//
// Only on arm64e; elsewhere nothing is signed.
#if __has_feature(ptrauth_calls)

// The state object behind the first switch row Settings put in the list itself, or NULL if it has
// none. Taken from the model rather than by searching the heap: the injection runs inside
// SwiftUI's update, where enumerating the malloc zones would hold each zone's lock (see PLHeap.h).
static const void *PLSampleToggleState(PLRootContext *ctx) {
    size_t viewTypeSize = PLSwiftTypeSize(ctx->viewTypeMeta);
    _Alignas(16) uint8_t scratch[256];
    if (viewTypeSize == 0 || viewTypeSize > sizeof(scratch)) return NULL;

    for (NSInteger i = 0; i < ctx->sectionCount; i++) {
        const void *section = PLSwiftArrayElement(ctx->snapshot, i, ctx->sectionStride);
        if (!section) continue;
        const void *items = (const uint8_t *)section + ctx->sectionItems;
        NSInteger count = PLSwiftArrayCount(items);
        for (NSInteger j = 0; j < count; j++) {
            const void *item = PLSwiftArrayElement(items, j, ctx->itemStride);
            if (!item) continue;
            const void *viewType = (const uint8_t *)item + ctx->itemViewType;
            if (PLSwiftEnumTag(viewType, ctx->viewTypeMeta) != ctx->toggleTag) continue;

            // Projecting rewrites the value in place, so a copy is projected instead.
            PLSwiftValueInitializeWithCopy(scratch, viewType, ctx->viewTypeMeta);
            PLSwiftEnumProject(scratch, ctx->viewTypeMeta);
            const void *state = *(const void *const *)(scratch + ctx->toggleState);
            // Only the address is wanted, and the model keeps the object alive.
            PLSwiftEnumInject(scratch, ctx->toggleTag, ctx->viewTypeMeta);
            PLSwiftValueDestroy(scratch, ctx->viewTypeMeta);
            if (state) return state;
        }
    }
    return NULL;
}

// Authentication that reports failure instead of trapping.
//
// ptrauth_auth_data compiles to an AUT plus a check that traps on mismatch, which is fatal when
// candidates are being tried: the first wrong one takes the process down. The bare instruction
// leaves a poisoned pointer instead, without turning -fptrauth-auth-traps off tweak-wide.
//
// The result is early-clobber so it cannot share a register with the modifier, which AUTIA also
// reads.
__attribute__((always_inline))
static inline const void *PLAuthenticated(const void *pointer, uint64_t discriminator) {
    const void *result;
    __asm__ ("mov %0, %1\n\tautia %0, %2"
             : "=&r"(result) : "r"(pointer), "r"(discriminator));
    return result;
}

// The discriminator a pointer was signed with, or -1 if none authenticates it.
static int32_t PLClosureDiscriminator(const void *pointer) {
    const void *bare = ptrauth_strip(pointer, ptrauth_key_function_pointer);
    if (!bare) return -1;
    for (uint32_t candidate = 0; candidate <= 0xFFFF; candidate++) {
        if (PLAuthenticated(pointer, candidate) == bare) return (int32_t)candidate;
    }
    return -1;
}

static BOOL PLClosureSigningMatches(PLRootContext *ctx) {
    const void *sample = PLSampleToggleState(ctx);
    // The providers report in asynchronously, so Apple's switch may not be in the list yet.
    if (!sample) {
        return NO;
    }

    // Two words, which is what a closure is; the size is checked rather than assumed.
    void *probe[2];
    if ((size_t)PLSwiftBoolClosureSize() > sizeof(probe)) return NO;
    // Never called; the callback is only there to give it a context, as a real one has.
    PLSwiftBoolClosureInitialize(probe, PLToggleChanged, NULL);
    int32_t ours = PLClosureDiscriminator(probe[0]);
    PLSwiftBoolClosureDestroy(probe);

    const void *theirs = *(const void *const *)((const uint8_t *)sample + ctx->stateSetIsOn);
    BOOL matches = ours >= 0 && PLAuthenticated(theirs, (uint64_t)ours) ==
                                ptrauth_strip(theirs, ptrauth_key_function_pointer);
    PLRootLog(@"[toggle] signing: discriminator=%#x matches=%d", ours, matches);
    return matches;
}
#else
static BOOL PLClosureSigningMatches(PLRootContext *ctx) { (void)ctx; return YES; }
#endif

// Settled once: the search runs inside SwiftUI's update, and neither side can change within a
// process.
static BOOL PLEnsureClosureSigning(PLRootContext *ctx) {
    static BOOL settled = NO;
    static BOOL matches = NO;
    if (settled) return matches;
    matches = PLClosureSigningMatches(ctx);
    // Only a definite answer is remembered: a NO may just mean Apple's switch was not in the list
    // yet, which a later rebuild may fix.
    if (matches) settled = YES;
    return matches;
}

// Builds the observable object behind one switch. NULL when the class or any of its stored
// properties could not be resolved, which is what makes the caller fall back to a link row.
static void *PLMakeToggleState(PLRootContext *ctx, BOOL isOn, PLToggleBinding *binding) {
    if (!ctx->toggleStateMeta || ctx->stateIsOn < 0 || ctx->stateSetIsOn < 0 ||
        ctx->stateRegistrar < 0) return NULL;
    // Checked before allocating, so there is no half-built object to dispose of afterwards.
    if (PLSwiftObservationRegistrarSize() <= 0 || PLSwiftBoolClosureSize() <= 0) return NULL;
    if (!PLEnsureClosureSigning(ctx)) return NULL;

    void *object = PLSwiftAllocObject(ctx->toggleStateMeta);
    if (!object) return NULL;

    // Every stored property is written before the object goes anywhere: swift_allocObject leaves
    // them uninitialised and the class's deinit releases two of them.
    gPLStateIsOnOffset = ctx->stateIsOn;
    *((uint8_t *)object + ctx->stateIsOn) = isOn ? 1 : 0;
    PLSwiftBoolClosureInitialize((uint8_t *)object + ctx->stateSetIsOn, PLToggleChanged, binding);
    PLSwiftObservationRegistrarInitialize((uint8_t *)object + ctx->stateRegistrar);

    return object;
}

// Turns a copied link row into a switch row. Returns NO without having touched the item when
// anything needed is missing, so the caller can still make it a link.
static BOOL PLSetItemToggle(PLRootContext *ctx, void *item, NSString *title, UIImage *icon,
                            NSDictionary *entry) {
    if (ctx->toggleTag == UINT32_MAX || !ctx->toggleMeta ||
        ctx->toggleIcon < 0 || ctx->toggleTitle < 0 || ctx->toggleState < 0 ||
        ctx->linkIcon < 0) return NO;

    const void *iconMeta = ctx->iconMeta;
    size_t iconSize = iconMeta ? PLSwiftTypeSize(iconMeta) : 0;
    size_t viewTypeSize = PLSwiftTypeSize(ctx->viewTypeMeta);
    _Alignas(16) uint8_t iconScratch[96];
    if (iconSize == 0 || iconSize > sizeof(iconScratch) || viewTypeSize == 0) return NO;

    void *viewType = (uint8_t *)item + ctx->itemViewType;
    uint32_t tag = PLSwiftEnumTag(viewType, ctx->viewTypeMeta);
    const char *caseName = PLSwiftEnumCaseName(ctx->viewTypeMeta, tag);
    if (!caseName || strcmp(caseName, PLNames()->linkCase) != 0) return NO;

    void *state = PLMakeToggleState(ctx, PLEntrySwitchValue(entry),
                                    PLBindingForTitle(title, entry));
    if (!state) return NO;

    // From here the item is being rewritten and there is no way back. The template's icon is the
    // only part of the link model worth keeping, and a toggle model does not necessarily keep its
    // fields where a link model does, so it is copied out before the old value is destroyed.
    PLSwiftEnumProject(viewType, ctx->viewTypeMeta);
    PLSwiftValueInitializeWithCopy(iconScratch, (uint8_t *)viewType + ctx->linkIcon, iconMeta);
    PLSwiftEnumInject(viewType, tag, ctx->viewTypeMeta);
    PLSwiftValueDestroy(viewType, ctx->viewTypeMeta);

    memset(viewType, 0, viewTypeSize);
    // A move, not a copy: the reference the scratch holds passes to the field.
    memcpy((uint8_t *)viewType + ctx->toggleIcon, iconScratch, iconSize);
    PLSwiftStringInitialize(title.UTF8String, (uint8_t *)viewType + ctx->toggleTitle);
    // The allocation's reference passes to the model, which releases it with the row.
    *(void **)((uint8_t *)viewType + ctx->toggleState) = state;

    PLWriteIcon(ctx, (uint8_t *)viewType + ctx->toggleIcon, title, icon);

    PLSwiftEnumInject(viewType, ctx->toggleTag, ctx->viewTypeMeta);
    return YES;
}

static BOOL PLSetItemAppearance(PLRootContext *ctx, void *item, NSString *title, UIImage *icon) {
    if (ctx->linkTitle < 0) return NO;
    void *viewType = (uint8_t *)item + ctx->itemViewType;
    uint32_t tag = PLSwiftEnumTag(viewType, ctx->viewTypeMeta);
    const char *caseName = PLSwiftEnumCaseName(ctx->viewTypeMeta, tag);
    if (!caseName || strcmp(caseName, PLNames()->linkCase) != 0) return NO;

    PLSwiftEnumProject(viewType, ctx->viewTypeMeta);
    PLSwiftStringAssign((uint8_t *)viewType + ctx->linkTitle, title.UTF8String);

    if (ctx->linkIcon >= 0) PLWriteIcon(ctx, (uint8_t *)viewType + ctx->linkIcon, title, icon);

    PLSwiftEnumInject(viewType, tag, ctx->viewTypeMeta);
    return YES;
}

// Gives an item its own identity. The template's identifier is an empty case, so it holds no
// references and can be overwritten before the carrier tag is injected.
static void PLSetItemIdentity(PLRootContext *ctx, void *item, NSString *key) {
    uint32_t tag = PLSwiftEnumTagNamed(ctx->itemIDMeta, kPLIdentifierCarrierCase);
    if (tag == UINT32_MAX) return;
    void *identifier = (uint8_t *)item + ctx->itemID;
    size_t size = PLSwiftTypeSize(ctx->itemIDMeta);
    if (size == 0) return;
    memset(identifier, 0, size);
    PLSwiftStringInitialize(key.UTF8String, identifier);
    PLSwiftEnumInject(identifier, tag, ctx->itemIDMeta);
}

// --- placing the section ------------------------------------------------------------------

// The name of the case a section's identifier holds, or NULL when it cannot be read.
static const char *PLSectionIdentityName(PLRootContext *ctx, const void *section) {
    if (!section || ctx->sectionID < 0 || !ctx->sectionIDMeta) return NULL;
    const void *identifier = (const uint8_t *)section + ctx->sectionID;
    return PLSwiftEnumCaseName(ctx->sectionIDMeta, PLSwiftEnumTag(identifier, ctx->sectionIDMeta));
}

// Whether a section is one Settings adds for a connected accessory: the AirPods row that appears
// at the bottom of the root list while they are paired and in range, and whatever else Apple
// lists the same way. Matched by substring because the case is named per accessory class and
// there is more than one of them.
static BOOL PLIsAccessorySection(const char *caseName) {
    return caseName != NULL &&
           (strcasestr(caseName, "headphone") != NULL || strcasestr(caseName, "accessor") != NULL);
}

// Whether a section in this snapshot already carries `tag` as its identity.
static BOOL PLSectionTagInUse(PLRootContext *ctx, uint32_t tag) {
    if (tag == UINT32_MAX) return YES;
    for (NSInteger i = 0; i < ctx->sectionCount; i++) {
        const void *section = PLSwiftArrayElement(ctx->snapshot, i, ctx->sectionStride);
        if (!section) continue;
        const void *identifier = (const uint8_t *)section + ctx->sectionID;
        if (PLSwiftEnumTag(identifier, ctx->sectionIDMeta) == tag) return YES;
    }
    return NO;
}

// The identity for the injected section: an empty case of the identifier enum that no section in
// this snapshot is using.
//
// The preferred case first; otherwise the search runs from the last case down, since a case
// Apple appended late is the least likely to name a section that is in the list. A case with a
// payload is no use: it would have to be built, and the identifier is only ever read as an
// identity here.
//
// Recomputed on every rebuild rather than settled once, so connecting or disconnecting an
// accessory mid-launch simply picks whatever is free at that moment.
static uint32_t PLSectionIdentityTag(PLRootContext *ctx) {
    if (ctx->sectionID < 0 || !ctx->sectionIDMeta) return UINT32_MAX;

    uint32_t preferred = PLSwiftEnumTagNamed(ctx->sectionIDMeta, kPLSectionIdentityCase);
    if (preferred != UINT32_MAX && !PLSectionTagInUse(ctx, preferred)) return preferred;

    for (uint32_t tag = PLSwiftEnumCaseCount(ctx->sectionIDMeta); tag-- > 0;) {
        if (PLSwiftEnumCaseHasPayload(ctx->sectionIDMeta, tag)) continue;
        if (PLSectionTagInUse(ctx, tag)) continue;
        PLRootLog(@"[inject] %s is taken; falling back to %s",
                  kPLSectionIdentityCase, PLSwiftEnumCaseName(ctx->sectionIDMeta, tag) ?: "?");
        return tag;
    }
    return UINT32_MAX;
}

// Whether a row is a plain link, which is what both of the row builders start from.
static BOOL PLItemIsLink(PLRootContext *ctx, const void *item) {
    const void *viewType = (const uint8_t *)item + ctx->itemViewType;
    const char *caseName = PLSwiftEnumCaseName(ctx->viewTypeMeta,
                                               PLSwiftEnumTag(viewType, ctx->viewTypeMeta));
    return caseName && strcmp(caseName, PLNames()->linkCase) == 0;
}

// The section the injected one is copied from, and the row inside it the rows are copied from.
//
// The lowest section whose first row is a plain link, rather than simply the last: while an
// accessory is connected the last section is Settings' own accessory section, whose row is not a
// link the row builders can rewrite. Accessory sections are skipped outright rather than by row
// shape, so the search does not depend on how their rows look in a given release.
static const void *PLTemplateSection(PLRootContext *ctx, const void **itemOut) {
    for (NSInteger i = ctx->sectionCount; i-- > 0;) {
        const void *section = PLSwiftArrayElement(ctx->snapshot, i, ctx->sectionStride);
        if (!section) continue;
        if (PLIsAccessorySection(PLSectionIdentityName(ctx, section))) continue;
        // Only a section whose identifier is an empty case: overwriting the copy's identity
        // counts on there being nothing to release, and a payload case marks a "NoGroup" section
        // with a different layout anyway.
        if (ctx->sectionID >= 0 && ctx->sectionIDMeta &&
            PLSwiftEnumCaseHasPayload(ctx->sectionIDMeta,
                                      PLSwiftEnumTag((const uint8_t *)section + ctx->sectionID,
                                                     ctx->sectionIDMeta))) continue;

        const void *items = (const uint8_t *)section + ctx->sectionItems;
        const void *item = PLSwiftArrayElement(items, 0, ctx->itemStride);
        if (!item || !PLItemIsLink(ctx, item)) continue;

        PLRootLog(@"[inject] copying section %td as the template", i);
        if (itemOut) *itemOut = item;
        return section;
    }
    return NULL;
}

// Where the injected section goes: above the accessory sections at the foot of the list, at the
// very end when there are none.
//
// Only a trailing run is stepped over, so an accessory-named section in the body of the list
// cannot pull the tweak section up with it. The tweaks stay last of Settings' own sections, as on
// iOS 17 and earlier, with the accessory sections underneath.
static NSInteger PLSectionInsertIndex(PLRootContext *ctx) {
    NSInteger index = ctx->sectionCount;
    while (index > 0) {
        const void *section = PLSwiftArrayElement(ctx->snapshot, index - 1, ctx->sectionStride);
        if (!section || !PLIsAccessorySection(PLSectionIdentityName(ctx, section))) break;
        index--;
    }
    return index;
}

// --- the snapshot's lookup tables ---------------------------------------------------------

// Beside its section array the snapshot keeps two tables, identifier to section
// (sectionIdentifierLookup) and identifier to row (itemIdentifierLookup), which Apple builds
// together with the array. Settings' search resolves a result to a row identifier and then looks
// the row up in the second table, hiding the result when it is missing ("... not found in
// currentDataModel, hiding result"), so a row that is only in the array can never be found.
//
// Entered after the section is complete. The section only when it has an identity of its own:
// one that kept the template's would replace the template's entry in the table.
static void PLEnterInLookups(PLRootContext *ctx, const void *section, BOOL sectionHasOwnIdentity,
                             const uint8_t *items, NSUInteger count) {
    const void *snapshotMeta = PLSwiftTypeByMangledName(PLNames()->snapshot);
    if (!snapshotMeta) { PLRootLog(@"[inject] no snapshot type; lookups left as they are"); return; }
    // Each table is used only when it holds exactly [identifier: model] for the types about to be
    // stored; a release that changed either is left untouched rather than corrupted.
    uint8_t *snapshot = (uint8_t *)ctx->snapshot;
    int32_t itemLookup = PLSwiftStructOffsetOfField(snapshotMeta, "itemIdentifierLookup");
    int32_t sectionLookup = PLSwiftStructOffsetOfField(snapshotMeta, "sectionIdentifierLookup");
    if (itemLookup >= 0 &&
        !PLSwiftDictionaryFieldMatches(snapshot + itemLookup, ctx->itemIDMeta, ctx->itemMeta)) itemLookup = -1;
    if (sectionLookup >= 0 &&
        !PLSwiftDictionaryFieldMatches(snapshot + sectionLookup, ctx->sectionIDMeta, ctx->sectionMeta)) sectionLookup = -1;

    NSUInteger entered = 0;
    if (itemLookup >= 0 && ctx->itemID >= 0) {
        for (NSUInteger i = 0; i < count; i++) {
            const uint8_t *item = items + i * ctx->itemStride;
            if (PLSwiftDictionarySetValue(snapshot + itemLookup, item + ctx->itemID, item,
                                          ctx->itemIDMeta, ctx->itemMeta)) entered++;
        }
    }
    BOOL sectionEntered = NO;
    if (sectionHasOwnIdentity && sectionLookup >= 0 && ctx->sectionID >= 0) {
        sectionEntered = PLSwiftDictionarySetValue(snapshot + sectionLookup,
                                                   (const uint8_t *)section + ctx->sectionID,
                                                   section, ctx->sectionIDMeta, ctx->sectionMeta);
    }
    PLRootLog(@"[inject] lookups: %lu of %lu row(s), section %d (offsets %d / %d)",
              (unsigned long)entered, (unsigned long)count, sectionEntered, itemLookup, sectionLookup);
    // Read only by the log, which release builds compile out.
    (void)entered;
    (void)sectionEntered;
}

void PLRootListInjectTweakSection(void) {
    PLRootContext ctx;
    if (!PLResolve(&ctx)) { PLRootLog(@"[inject] model not reachable"); return; }

#if DEBUG
    PLRootLog(@"[inject] sections: count %td capacity %td",
              ctx.sectionCount, PLSwiftArrayCapacity(ctx.snapshot));
    for (NSInteger i = 0; i < ctx.sectionCount; i++) {
        const void *sec = PLSwiftArrayElement(ctx.snapshot, i, ctx.sectionStride);
        if (!sec) continue;
        const void *items = (const uint8_t *)sec + ctx.sectionItems;
        PLRootLog(@"[inject]   section %td (%s) items: count %td capacity %td",
                  i, PLSectionIdentityName(&ctx, sec) ?: "?",
                  PLSwiftArrayCount(items), PLSwiftArrayCapacity(items));
    }
#endif

    NSArray<NSString *> *titles = PLTweakTitles();
    PLRootLog(@"[inject] %lu tweak(s): %@", (unsigned long)titles.count,
              [titles componentsJoinedByString:@", "]);
    if (titles.count == 0) return;

    // A plain link section serves as the template: the shape the injected rows need. Copying one
    // avoids constructing a Swift value from nothing.
    const void *templateItem = NULL;
    const void *templateSection = PLTemplateSection(&ctx, &templateItem);
    if (!templateSection || !templateItem) {
        PLRootLog(@"[inject] no link section to copy");
        return;
    }
    // Both read the list as Apple left it, so they are settled before anything moves.
    NSInteger index = PLSectionInsertIndex(&ctx);
    uint32_t sectionTag = PLSectionIdentityTag(&ctx);

    // The new section is built aside and only then inserted, so the list never sees half of one.
    // One scratch value is enough for the items: appending copies it.
    void *section = calloc(1, ctx.sectionStride);
    void *item = calloc(1, ctx.itemStride);
    if (!section || !item) { free(section); free(item); return; }
    PLSwiftValueInitializeWithCopy(section, templateSection, ctx.sectionMeta);
    void *items = (uint8_t *)section + ctx.sectionItems;
    PLSwiftArrayRemoveAll(items, ctx.itemMeta);

    for (NSUInteger i = 0; i < titles.count; i++) {
        PLSwiftValueInitializeWithCopy(item, templateItem, ctx.itemMeta);
        PLSetItemIdentity(&ctx, item, PLIdentityKeyForTitle(titles[i]));
        NSDictionary *record = PLEntriesByTitle()[titles[i]];
        UIImage *image = PLIconForEntry(record);
        NSDictionary *entry = record[@"entry"];
        // A switch entry becomes a switch row where the model allows it, a link row where not.
        BOOL inlineSwitch = PLEntryIsInlineSwitch(entry);
        if (inlineSwitch) PLRootLog(@"[inject] %@ is an inline switch entry", titles[i]);
        BOOL placed = inlineSwitch && PLSetItemToggle(&ctx, item, titles[i], image, entry);
        if (placed) {
            PLRootLog(@"[inject] row %lu (%@) is a switch", (unsigned long)i, titles[i]);
        } else if (!PLSetItemAppearance(&ctx, item, titles[i], image)) {
            PLRootLog(@"[inject] row %lu is not a link; aborting", (unsigned long)i);
            PLSwiftValueDestroy(item, ctx.itemMeta);
            PLSwiftValueDestroy(section, ctx.sectionMeta);
            free(item);
            free(section);
            return;
        }
        PLSwiftArrayInsertValue(items, item, (NSInteger)i, ctx.itemMeta);
        PLSwiftValueDestroy(item, ctx.itemMeta);
    }
    free(item);

    BOOL ownIdentity = ctx.sectionID >= 0 && sectionTag != UINT32_MAX;
    if (ownIdentity) {
        // The template's identifier is an empty case, so it holds nothing to release.
        void *identifier = (uint8_t *)section + ctx.sectionID;
        memset(identifier, 0, PLSwiftTypeSize(ctx.sectionIDMeta));
        PLSwiftEnumInject(identifier, sectionTag, ctx.sectionIDMeta);
        PLRootLog(@"[inject] section identity set to %s (tag %u)",
                  PLSwiftEnumCaseName(ctx.sectionIDMeta,
                                      PLSwiftEnumTag(identifier, ctx.sectionIDMeta)) ?: "?",
                  sectionTag);
    } else {
        // No empty case is free, so the copy keeps the template's identity and SwiftUI draws only
        // one of the two. Injected anyway: a section that may not appear is no worse than none.
        PLRootLog(@"[inject] no free section identity; the copy keeps the template's");
    }
    PLSwiftArrayInsertValue((void *)ctx.snapshot, section, index, ctx.sectionMeta);
    PLRootLog(@"[inject] section %td holds %lu row(s)", index, (unsigned long)titles.count);

    const void *first = PLSwiftArrayElement(items, 0, ctx.itemStride);
    if (first) PLEnterInLookups(&ctx, section, ownIdentity, first, titles.count);
    PLSwiftValueDestroy(section, ctx.sectionMeta);
    free(section);
}

// When the app last came back to the foreground. Settings rewrites its selection on the way back
// in, which on an expanded split view has to be told apart from the user picking another row.
static CFTimeInterval gPLForegroundAt = 0;
static const CFTimeInterval kPLForegroundGrace = 2.0;

// Whether the re-assertion below has already been logged for this return to the foreground.
static BOOL gPLReassertLogged = NO;

void PLRootListNoteForeground(void) {
    gPLForegroundAt = CACurrentMediaTime();
    gPLReassertLogged = NO;
}

// Puts the selection back on the row whose pane the detail column is showing. Defined further
// down, beside the pane cache it reads.
static void PLReassertSelectionForPane(UIViewController *pane);

// --- holding the root list's scroll position -------------------------------------------------
//
// Refusing a removal has a side effect. SwiftUI has already recorded the pop it asked for, and
// putting the root list back together resets its scroll offset to the top. Nothing of that is
// visible at the time -- the list is behind the pushed pane -- but the user navigating back later
// finds Settings at the very top instead of where they left it.
//
// So the offset is taken at the moment a removal is refused and written back over the next few
// runloop turns, while the list is still off screen.

static UIView *PLFirstScrollView(UIView *view, int depth) {
    if (!view || depth > 40) return nil;
    if ([view isKindOfClass:UIScrollView.class]) return view;
    for (UIView *subview in view.subviews) {
        UIView *found = PLFirstScrollView(subview, depth + 1);
        if (found) return found;
    }
    return nil;
}

UIScrollView *PLRootListRootScrollView(void) {
    UIWindow *key = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) if (window.isKeyWindow) key = window;
    }
    // The bottom of the navigation stack, not whatever pane is pushed on top of it.
    UINavigationController *navigation = nil;
    for (UIViewController *controller = key.rootViewController; controller; ) {
        if ([controller isKindOfClass:UINavigationController.class]) {
            navigation = (UINavigationController *)controller;
            break;
        }
        controller = controller.childViewControllers.firstObject;
    }
    UIViewController *root = navigation.viewControllers.firstObject;
    return (UIScrollView *)PLFirstScrollView(root.viewIfLoaded, 0);
}

static CGFloat gPLHeldOffset = 0;
static CFTimeInterval gPLHoldScrollUntil = 0;
static const CFTimeInterval kPLScrollHold = 1.0;

void PLRootListHoldRootScroll(void) {
    CFTimeInterval now = CACurrentMediaTime();
    // A hold already running keeps the offset it started with, and only has its deadline pushed
    // out. By the time a second call arrives the list is often already moving, and capturing again
    // would pin it wherever it happened to be.
    if (now < gPLHoldScrollUntil) {
        gPLHoldScrollUntil = now + kPLScrollHold;
        return;
    }
    UIScrollView *scroll = PLRootListRootScrollView();
    if (!scroll) return;
    gPLHeldOffset = scroll.contentOffset.y;
    gPLHoldScrollUntil = now + kPLScrollHold;
    PLRootLog(@"[scroll] holding the root list at y=%.0f", gPLHeldOffset);
}

// Whether a programmatic scroll of the root list should be dropped.
//
// Correcting the offset afterwards is always one drawn frame late: the reveal is set inside
// CoreAnimation's commit, so the frame carrying it reaches the screen before anything outside that
// commit can run. That frame is the flicker. Refusing the scroll while the hold is running means
// there is nothing to correct and nothing to draw.
//
// Only the root list, only while a hold is running, and never while the user has the list in their
// hands. Dragging sets the offset through the property, which is a different entry point and stays
// untouched either way.
BOOL PLRootListShouldRefuseScroll(UIScrollView *scroll) {
    if (CACurrentMediaTime() > gPLHoldScrollUntil) return NO;
    if (!scroll || scroll.isTracking || scroll.isDragging) return NO;
    return scroll == PLRootListRootScrollView();
}

// Reapplied for a moment rather than once: the movement does not always arrive in the same runloop
// turn as the event that causes it.
static void PLApplyHeldScroll(void) {
    if (CACurrentMediaTime() > gPLHoldScrollUntil) return;
    UIScrollView *scroll = PLRootListRootScrollView();
    // Never against the user: a list being dragged is one that is on screen and in their hands.
    if (!scroll || scroll.isTracking || scroll.isDragging) return;
    if (fabs(scroll.contentOffset.y - gPLHeldOffset) < 1) return;

    // Taken off the layer before the offset is written back. Revealing a row is an animation, and
    // writing the offset underneath one that keeps running is a tug of war the user can watch:
    // the list travels most of the way to the top and is then dragged back. Removing the animation
    // first turns that into no movement at all. Bounded to the hold, so nothing else the scroll
    // view animates is affected outside it.
    if (scroll.layer.animationKeys.count) [scroll.layer removeAllAnimations];
    // Assigned through the property rather than -setContentOffset:animated:, which is refused for
    // this scroll view while the hold is running.
    scroll.contentOffset = CGPointMake(scroll.contentOffset.x, gPLHeldOffset);
}

// --- filling the detail column -------------------------------------------------------------
//
// An expanded split view does not push its destination: SwiftUI hosts it as a child view
// controller of the detail column's NavigationStack during its own commit, so no navigation
// method is called and the push substitution in Tweak.xm never runs. The column is filled
// directly instead.
//
// The detail hierarchy, as observed on 18.7.9:
//
//   UIKitSplitViewController
//     UIKitNavigationController (sidebar)  -> NavigationStackHostingController -> the list
//     UIKitNavigationController (detail)   -> NavigationStackHostingController -> <destination>
//
// What is filled is the split view's secondary column, not the NavigationStackHostingController
// one level down: SwiftUI rewrites the inner host's content at every commit, so a controller set
// there does not survive, while the column's own stack is left alone once set.

// The split view backing NavigationSplitView, wherever it sits in the hierarchy. A collapsed
// layout has one too, so finding it says nothing about which path applies; PLDetailColumn
// decides that.
static UISplitViewController *PLFindSplitViewController(UIViewController *controller, int depth) {
    if (!controller || depth > 30) return nil;
    if ([controller isKindOfClass:UISplitViewController.class]) return (UISplitViewController *)controller;
    UISplitViewController *found = PLFindSplitViewController(controller.presentedViewController, depth + 1);
    if (found) return found;
    for (UIViewController *child in controller.childViewControllers) {
        found = PLFindSplitViewController(child, depth + 1);
        if (found) return found;
    }
    return nil;
}

// SwiftUI's own detail root (a NavigationStackHostingController). Held while a tweak pane
// occupies the column and put back once a non-tweak row is selected: filling the column evicts
// the host, and SwiftUI never restores a host it did not remove itself, so an evicted one has to
// be returned or Apple's own rows stop rendering. Retained by hand, because setting the column's
// stack releases the column's reference and nothing else here owns it.
static UIViewController *gPLSavedHost = nil;

static UINavigationController *PLDetailColumn(void) {
    UIWindow *key = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) if (window.isKeyWindow) key = window;
    }
    UISplitViewController *split = PLFindSplitViewController(key.rootViewController, 0);
    if (!split) return nil;

    // A collapsed split view has no detail column on screen: the sidebar's navigation stack is
    // what the user sees, the destination arrives by push, and the secondary column sits off
    // screen. Filling it there would take the pane back out of the stack the push hook just put
    // it on, leaving a row that opens to nothing.
    //
    // This is a question about the window, not about the device, so it is asked of the split view
    // rather than of the idiom or the iOS version: a Stage Manager or resized window makes an iPad
    // collapse, and a phone wide enough to stay expanded wants the column filled. It is also not
    // settled once -- the window can be dragged between the two while Settings runs -- so it is
    // asked again on every pass.
    BOOL collapsed = split.isCollapsed;

    static int lastCollapsed = -1;
    if (lastCollapsed != (int)collapsed) {
        lastCollapsed = (int)collapsed;
        PLRootLog(@"[open] split view is %s", collapsed ? "collapsed -- panes arrive by push"
                                                        : "expanded -- panes go in the detail column");

        // The saved host does not survive the change in either direction: it is the root of a
        // column that has just been collapsed away, or of the one that stood there before the
        // window was widened and SwiftUI built a fresh host. Restoring a stale host would show a
        // detail view belonging to a layout that no longer exists.
        [gPLSavedHost release];
        gPLSavedHost = nil;
    }
    if (collapsed) return nil;

    UIViewController *column = [split viewControllerForColumn:UISplitViewControllerColumnSecondary];
    return [column isKindOfClass:UINavigationController.class] ? (UINavigationController *)column : nil;
}

// Idempotent: acts only when the column is not already showing the right thing, so it can be
// called on every runloop turn and from the containment hook without redundant work.
void PLRootListFillDetailColumn(void) {
    // Setting the column's stack re-enters this through the containment callbacks of the
    // controllers going in and out; acting on that half-applied stack would swap again.
    static BOOL busy = NO;
    if (busy) return;

    UINavigationController *column = PLDetailColumn();
    if (!column) return;

    UIViewController *pane = PLRootListPaneForCurrentSelection();
    if (!pane) {
        // Coming back from the background, Settings rewrites the selection onto a row of its own
        // while one of our panes is still in the column. Restoring the host here is what deselects
        // the tweak and puts an Apple page back -- the split view's equivalent of the pop the phone
        // refuses. So for a moment after the app returns, the selection is put back instead.
        //
        // Bounded by the same kind of window as the pop refusal, and for the same reason: outside
        // it, a selection that is no longer ours is the user picking another row, and forcing ours
        // back would leave Apple's rows unopenable.
        if (PLRootListIsFilledContainer(column.viewControllers.firstObject) &&
            CACurrentMediaTime() - gPLForegroundAt < kPLForegroundGrace) {
            // Before the selection is put back, not after: the row Settings selected in our place
            // sits near the top of the list, SwiftUI scrolls there to reveal it, and by the time
            // the selection is ours again that scroll is already under way. Taken here, the offset
            // is still the one the user left behind.
            PLRootListHoldRootScroll();
            PLReassertSelectionForPane(column.viewControllers.firstObject);
            return;
        }
        if (gPLSavedHost && column.viewControllers.firstObject != gPLSavedHost) {
            busy = YES;
            @try { [column setViewControllers:@[gPLSavedHost] animated:NO]; }
            @catch (NSException *exception) {
                PLRootLog(@"[open] restore raised %@: %@", exception.name, exception.reason);
            }
            busy = NO;
        }
        return;
    }

    // The root is what matters, not the depth: a pane navigates within the column -- its root
    // controller is the column, so a page it pushes lands on top of itself -- and this runs in the
    // containment callback of that very push. Requiring a stack of exactly one would reset the
    // column the moment the pane pushed, taking the user straight back out of every subpage.
    if (column.viewControllers.firstObject == pane) return;

    // Remember the host for the later restore, but never one of our own panes: with one pane
    // already in the column and another tweak selected, the column's root is that first pane, and
    // saving it would put a tweak pane where Apple's page belongs on every restore afterwards.
    UIViewController *root = column.viewControllers.firstObject;
    if (root && root != pane && root != gPLSavedHost && !PLRootListIsFilledContainer(root)) {
        [gPLSavedHost release];
        gPLSavedHost = [root retain];
    }

    // A tweak pane reaches its navigation stack through its root controller, and the column is a
    // navigation controller, so it is what the pane is given -- as on the push path.
    [(PSViewController *)pane setRootController:(id)column];
    busy = YES;
    @try { [column setViewControllers:@[pane] animated:NO]; }
    @catch (NSException *exception) {
        PLRootLog(@"[open] detail fill raised %@: %@", exception.name, exception.reason);
    }
    busy = NO;
}

// --- injecting into Apple's own rebuild --------------------------------------------------

// The snapshot last injected into: its buffer address and the section count left behind.
//
// The address alone is not an identity. Apple frees a snapshot buffer and later allocates another
// at the same address -- 0x5e4fc8a00 served two different snapshots within one launch here -- and
// a fresh list mistaken for the one already handled is skipped, so it reaches the screen without
// any of the tweak rows in it. Carrying the count as well costs nothing, since both words are
// loaded anyway, and the pair only matches when the array really is the one left behind; anything
// else is treated as a rebuild and injected into.
static const void *gPLInjectedInto = NULL;
static NSInteger gPLInjectedCount = -1;

static void PLInjectIfNewSnapshot(PLRootContext *ctx, const char *source) {
    static BOOL injecting = NO;
    // Keeps almost every call to a couple of loads.
    const void *storage = *(const void *const *)ctx->snapshot;
    if (injecting || !storage || (storage == gPLInjectedInto && ctx->sectionCount == gPLInjectedCount)) return;

    PLRootLog(@"[injector] new snapshot %p with %td sections (%s)", storage, ctx->sectionCount, source);
    (void)source;
    injecting = YES;
    PLRootListInjectTweakSection();
    injecting = NO;

    // Read back afterwards rather than remembered from before: the insertion may replace this very
    // pointer, and recording the old one would make the next call mistake the new buffer for
    // Apple's next rebuild.
    gPLInjectedInto = *(const void *const *)ctx->snapshot;
    gPLInjectedCount = PLSwiftArrayCount(ctx->snapshot);
}

static void PLInjectOnNewSnapshot(CFRunLoopObserverRef observer, CFRunLoopActivity activity, void *info) {
    // Ahead of everything else, and ahead of the model resolving: the scroll position has to be
    // put back whether or not the list is reachable this turn.
    PLApplyHeldScroll();

    PLRootContext ctx;
    if (!PLResolve(&ctx)) return;

    // The containment hook lands the first fill in the commit that would otherwise flash Apple's
    // own destination; this turn-by-turn pass covers restoring the host and any selection the
    // hook does not witness.
    PLRootListFillDetailColumn();

    PLInjectIfNewSnapshot(&ctx, "observer");
}

// The held position is written back twice per runloop pass, from either side of CoreAnimation's
// commit. The pass that starts a reveal sets the offset inside that commit, so a correction only
// at the top of the next pass arrives a drawn frame late -- which is exactly the flicker this is
// meant to remove.
static void PLApplyHeldScrollAfterCommit(CFRunLoopObserverRef observer,
                                         CFRunLoopActivity activity, void *info) {
    PLApplyHeldScroll();
}

// --- injecting from inside the mutation (iOS 27) ------------------------------------------
//
// The iOS 27 list builds its snapshot when first read, stores it through
// ObservationRegistrar.withMutation(of:keyPath:_:) and hands back what was stored. Adding the
// section right after that store puts it in what the list renders, whereas the runloop observer
// can come too late on a slow device. The observer stays as a fallback. Approach taken from
// github.com/owngoal-dev/preferenceloader (LGPL-3.0).
//
// The function is generic and rethrows: result, subject by address, key path, closure and its
// context, the result type and the Observable witness table; the registrar in the self register
// and the error register.
typedef __attribute__((swiftcall)) void (*PLWithMutationFn)(
    __attribute__((swift_indirect_result)) void *result, const void *subject, const void *keyPath,
    const void *mutation, const void *context, const void *resultType, const void *witness,
    __attribute__((swift_context)) void *registrar, __attribute__((swift_error_result)) void **error);

static PLWithMutationFn PLOriginalWithMutation;

__attribute__((swiftcall)) static void PLWithMutation(
    __attribute__((swift_indirect_result)) void *result, const void *subject, const void *keyPath,
    const void *mutation, const void *context, const void *resultType, const void *witness,
    __attribute__((swift_context)) void *registrar, __attribute__((swift_error_result)) void **error) {
    PLOriginalWithMutation(result, subject, keyPath, mutation, context, resultType, witness,
                           registrar, error);
    if (*error || !NSThread.isMainThread) return;

    // Every @Observable object in Settings comes through here (@Observable applies to classes
    // only, so the subject is an object reference). All but the list leave at this comparison.
    static Class listClass;
    if (!listClass) listClass = objc_getClass(kPLSidebarNames.listClass);
    id object = *(__unsafe_unretained id const *)subject;
    if (!listClass || !object || object_getClass(object) != listClass) return;

    if (gPLMutatedModel != object) {
        [gPLMutatedModel release];
        gPLMutatedModel = [object retain];
    }
    PLRootContext ctx;
    if (PLResolve(&ctx)) PLInjectIfNewSnapshot(&ctx, "mutation");
}

void PLRootListHookMutations(void) {
    void *symbol = dlsym(RTLD_DEFAULT, "$s11Observation0A9RegistrarV12withMutation2of7keyPath_q0_x_"
                                       "s03KeyG0Cyxq_Gq0_yKXEtKAA10ObservableRzr1_lF");
    if (symbol) MSHookFunction(symbol, (void *)PLWithMutation, (void **)&PLOriginalWithMutation);
    PLRootLog(@"[injector] withMutation %@", symbol ? @"hooked" : @"not found");
}

void PLRootListInstallInjector(void) {
    static CFRunLoopObserverRef afterCommit;
    if (!afterCommit) {
        afterCommit = CFRunLoopObserverCreate(kCFAllocatorDefault, kCFRunLoopBeforeWaiting, true,
                                              3000000, PLApplyHeldScrollAfterCommit, NULL);
        if (afterCommit) CFRunLoopAddObserver(CFRunLoopGetMain(), afterCommit, kCFRunLoopCommonModes);
    }

    static CFRunLoopObserverRef observer;
    if (observer) return;
    // Ahead of CoreAnimation, whose commit observer sits at order 2000000 and is where SwiftUI
    // evaluates.
    observer = CFRunLoopObserverCreate(kCFAllocatorDefault,
                                       kCFRunLoopBeforeTimers | kCFRunLoopBeforeWaiting,
                                       true, -2000000, PLInjectOnNewSnapshot, NULL);
    if (!observer) return;
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, kCFRunLoopCommonModes);
    PLRootLog(@"[injector] installed");
}

// --- opening a row ------------------------------------------------------------------------

@implementation PLEntryPaneController

// The specifiers are handed over before the pane is shown, so there is nothing to load here.
// Answering with the ivar also keeps the plist-loading path out of reach when this is being used
// only to resolve a link entry's specifier.
- (id)specifiers {
    return _specifiers;
}

- (void)setPaneSpecifiers:(NSArray *)specifiers {
    NSMutableArray *copy = [specifiers mutableCopy];
    [_specifiers release];
    _specifiers = copy;
}

@end

// Whether the row is a control the user operates rather than a link. A closed set rather than
// everything that is not a link, so an unknown cell keeps the path it has always taken.
static BOOL PLSpecifierIsControl(PSSpecifier *specifier) {
    // An older Preferences without the property keeps that path too.
    if (![specifier respondsToSelector:@selector(cellType)]) return NO;
    switch (specifier.cellType) {
        case PSSwitchCell:
        case PSSliderCell:
        case PSSegmentCell:
        case PSEditTextCell:
        case PSSecureEditTextCell:
        case PSEditTextViewCell:
        case PSButtonCell:
            return YES;
        default:
            return NO;
    }
}

// Builds the controller a PreferenceLoader entry points at.
//
// Instantiating the entry's class directly is not enough: a preference controller is configured
// by its PSSpecifier and comes up empty without one. libprefs already turns an entry into
// specifiers and resolves a specifier into a controller, so both steps go through it.
//
// A control entry has no class to instantiate and is shown in a PLEntryPaneController holding its
// own specifiers.
static UIViewController *PLControllerForEntry(NSDictionary *record) {
    // Held for the duration: the specifier machinery reads from these long after this function
    // has handed them over.
    NSDictionary *entry = [[record[@"entry"] retain] autorelease];
    NSString *name = [[record[@"name"] retain] autorelease];
    if (![entry isKindOfClass:NSDictionary.class]) return nil;
    NSString *source = PLEntrySourceDirectory(record);

    // A fresh host per pane: the specifier machinery writes through the target it is given, so one
    // controller serving every pane accumulates state from panes that are gone. It is owned by the
    // pane it produces, which refers back to it.
    //
    // Built as the pane's own class either way -- for a control entry the host is the pane, and
    // libprefs passes the receiver as the specifier's target, which is how a PSSwitchCell reads
    // and writes its default.
    PLEntryPaneController *host = [[PLEntryPaneController alloc] init];
    if (![host respondsToSelector:@selector(specifiersFromEntry:sourcePreferenceLoaderBundlePath:title:)]) {
        PLRootLog(@"[open] libprefs entry point missing");
        [host release];
        return nil;
    }

    NSArray *specifiers = [host specifiersFromEntry:entry
                   sourcePreferenceLoaderBundlePath:source
                                              title:name];
    PSSpecifier *specifier = specifiers.firstObject;
    if (!specifier) {
        PLRootLog(@"[open] no specifier for %@", name);
        [host release];
        return nil;
    }

    if (PLSpecifierIsControl(specifier)) {
        // An empty group in front: a control that is the first specifier belongs to no section.
        NSMutableArray *paneSpecifiers = [NSMutableArray arrayWithObject:[PSSpecifier emptyGroupSpecifier]];
        [paneSpecifiers addObjectsFromArray:specifiers];
        [host setPaneSpecifiers:paneSpecifiers];
        // Parented as a resolved pane below is.
        [host setRootController:(id)host];
        [host setParentController:nil];
        PLRootLog(@"[open] %@ is a control entry (cell %ld); giving it a pane of its own",
                  name, (long)specifier.cellType);
        return [host autorelease];
    }

    UIViewController *controller = (UIViewController *)[host controllerForSpecifier:specifier];
    if (![controller isKindOfClass:UIViewController.class]) {
        PLRootLog(@"[open] controllerForSpecifier gave %@", controller);
        [host release];
        return nil;
    }
    // Parented to itself rather than to the throwaway host. Opened from a real list, a pane's
    // parentController and rootController are controllers that are in the hierarchy and on
    // screen; the host here exists only to resolve the specifier and is attached to nothing, so
    // pointing the pane at it would hand it a parent that is in no hierarchy.
    if ([controller respondsToSelector:@selector(setRootController:)]) {
        [(PSViewController *)controller setRootController:(id)controller];
    }
    if ([controller respondsToSelector:@selector(setParentController:)]) {
        [(PSViewController *)controller setParentController:nil];
    }

    static const void *kPLSpecifiersKey = &kPLSpecifiersKey;
    static const void *kPLHostKey = &kPLHostKey;
    objc_setAssociatedObject(controller, kPLSpecifiersKey, specifiers, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(controller, kPLHostKey, host, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [host release];
    return controller;
}

static const void *kPLFilledKey = &kPLFilledKey;

BOOL PLRootListIsFilledContainer(UIViewController *controller) {
    return controller && objc_getAssociatedObject(controller, kPLFilledKey) != nil;
}

// The row's identifier is one Apple does not know, but it still resolves to the legacy hosting
// path, so Settings pushes the right kind of container and simply has nothing to put in it.
// Substituting the pane into that push keeps the transition, the back button and the title bar
// Apple's own.

static NSString *PLSelectedTweakTitle(PLRootContext *ctx);

// One pane per tweak, kept for the life of the process. Building a new one on every tap releases
// the previous one while its navigation transition is still running, and the layout engine goes
// on touching its views. Keeping them also avoids running the specifier machinery twice for the
// same pane. Settings reuses its own controllers the same way.
static NSMutableDictionary<NSString *, UIViewController *> *PLPaneCache(void) {
    static NSMutableDictionary *panes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ panes = [[NSMutableDictionary alloc] init]; });
    return panes;
}

UIViewController *PLRootListPaneForCurrentSelection(void) {
    PLRootContext ctx;
    if (!PLResolve(&ctx)) return nil;

    NSString *title = PLSelectedTweakTitle(&ctx);
    if (!title) return nil;

    UIViewController *pane = PLPaneCache()[title];
    if (!pane) {
        NSDictionary *record = PLEntriesByTitle()[title];
        pane = record ? PLControllerForEntry(record) : nil;
        if (!pane) { PLRootLog(@"[open] no controller for %@", title); return nil; }
        PLPaneCache()[title] = pane;

        // Set once at build time, not on every lookup: the detail path asks for the pane on every
        // runloop turn, and a tweak that manages navigationItem.title itself -- hiding it at the
        // top of its scroll and revealing it further down -- would have it pinned visible.
        pane.title = title;
        pane.navigationItem.title = title;
        // Marked so the pop refusal can tell this pane apart from anything else on the stack.
        objc_setAssociatedObject(pane, kPLFilledKey, pane, OBJC_ASSOCIATION_ASSIGN);
        PLRootLog(@"[open] built the pane for %@", title);
    }
    return pane;
}

// Defined below, with the rest of the selection reading.
static uint8_t *PLSelectionField(PLRootContext *ctx);
static uint8_t PLSelectionDiscriminator(PLRootContext *ctx, const uint8_t *selection);

static NSString *PLTitleForPane(UIViewController *pane) {
    for (NSString *title in PLPaneCache()) {
        if (PLPaneCache()[title] == pane) return title;
    }
    return nil;
}

static void PLReassertSelectionForPane(UIViewController *pane) {
    NSString *title = PLTitleForPane(pane);
    if (!title) return;

    PLRootContext ctx;
    if (!PLResolve(&ctx)) return;
    uint8_t *selection = PLSelectionField(&ctx);
    size_t size = PLSwiftTypeSize(ctx.itemIDMeta);
    uint32_t tag = PLSwiftEnumTagNamed(ctx.itemIDMeta, kPLIdentifierCarrierCase);
    if (!selection || size == 0 || tag == UINT32_MAX) return;
    // A real none is left alone: it means nothing is selected, not that something else was
    // selected in our place.
    if (PLSelectionDiscriminator(&ctx, selection) == 0xff) return;

    // The value being replaced is a live identifier that may own a String, so it is destroyed
    // through its own witness rather than overwritten -- what Swift itself does on assignment.
    PLSwiftValueDestroy(selection, ctx.itemIDMeta);
    memset(selection, 0, size);
    PLSwiftStringInitialize(PLIdentityKeyForTitle(title).UTF8String, selection);
    PLSwiftEnumInject(selection, tag, ctx.itemIDMeta);

    if (!gPLReassertLogged) {
        gPLReassertLogged = YES;
        PLRootLog(@"[open] selection put back on %@ after returning to the foreground", title);
    }
}

// The model's own selection field.
//
// Uses the instance the context already resolved: a heap walk on every runloop turn is enough to
// make Settings stop responding to the taps this is meant to notice.
//
// It holds an Optional<PrimarySettingsListItemIdentifier> whose discriminator rides in the
// payload's spare bits -- byte 32, where 0xff is none -- so the bytes at this address are the
// identifier itself, and a valid identifier written there reads back as .some of that value.
//
// On iOS 27 the list only points at an object holding the selection. That object is of a generic
// class, and is read only when it is exactly the class expected.
static uint8_t *PLSelectionField(PLRootContext *ctx) {
    if (PLNames()->sidebar) {
        static const void *selectionMeta;
        static int32_t stateOffset = -1, storageOffset = -1;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            Class listClass = objc_getClass(PLNames()->listClass);
            Ivar state = listClass ? class_getInstanceVariable(listClass, "_selectionState") : NULL;
            selectionMeta = PLSwiftTypeByMangledName(PLNames()->selection);
            if (state) stateOffset = (int32_t)ivar_getOffset(state);
            if (selectionMeta) storageOffset = PLSwiftClassOffsetOfField(selectionMeta, "currentSelectionStorage");
            PLRootLog(@"[select] state at %d, storage at %d", stateOffset, storageOffset);
        });
        if (!ctx->model || stateOffset < 0 || storageOffset < 0) return NULL;
        void *state = *(void *const *)((const uint8_t *)(void *)ctx->model + stateOffset);
        if (!state || (const void *)object_getClass((id)state) != selectionMeta) return NULL;
        return (uint8_t *)state + storageOffset;
    }

    Class listModel = object_getClass(ctx->model);
    Ivar ivar = listModel ? class_getInstanceVariable(listModel, "effectiveSelection") : NULL;
    if (!ivar || !ctx->model) return NULL;
    return (uint8_t *)(__bridge void *)ctx->model + ivar_getOffset(ivar);
}

// 0xff when nothing is selected. Asked through the type's witnesses on iOS 27, where none is not
// marked in byte 32.
static uint8_t PLSelectionDiscriminator(PLRootContext *ctx, const uint8_t *selection) {
    if (!PLNames()->sidebar) return selection[32];
    if (PLSwiftOptionalIsNone(selection, ctx->itemIDMeta)) return 0xff;
    return (uint8_t)MIN(PLSwiftEnumTag(selection, ctx->itemIDMeta), 0xfeu);
}

static NSString *PLTitleForItemID(PLRootContext *ctx, const void *identifier);

// Reads the list's current selection and reports the tweak it names, or nil.
static NSString *PLSelectedTweakTitle(PLRootContext *ctx) {
    const uint8_t *selection = PLSelectionField(ctx);
    if (!selection) return nil;

    static uint8_t lastDiscriminator = 0xff;
    uint8_t discriminator = PLSelectionDiscriminator(ctx, selection);
    if (discriminator != lastDiscriminator) {
        lastDiscriminator = discriminator;
        PLRootLog(@"[select] discriminator %u", discriminator);
    }
    if (discriminator == 0xff) return nil;
    return PLTitleForItemID(ctx, selection);
}

// The tweak a PrimarySettingsListItemIdentifier value names, or nil when it is not one of ours.
// Reads the selection and the rows alike.
static NSString *PLTitleForItemID(PLRootContext *ctx, const void *identifier) {
    if (!identifier || !ctx->itemIDMeta) return nil;

    // The identifier enum is a large multi-payload type -- 113 bytes on iOS 18, where a case ahead
    // of connectedHeadphone carries a wide struct -- so the buffer is sized from the stride the
    // runtime reports. The cap makes an unexpectedly huge type fail the guard rather than overrun
    // the stack.
    size_t size = PLSwiftTypeSize(ctx->itemIDMeta);
    uint8_t copy[256];
    if (size == 0 || size > sizeof(copy)) return nil;
    memcpy(copy, identifier, size);
    if (PLSwiftEnumTag(copy, ctx->itemIDMeta)
        != PLSwiftEnumTagNamed(ctx->itemIDMeta, kPLIdentifierCarrierCase)) return nil;

    // Projected on the copy, never on the model's own value: projecting strips the tag.
    PLSwiftEnumProject(copy, ctx->itemIDMeta);
    char *key = PLSwiftStringCopyUTF8(copy);
    if (!key) return nil;
    NSString *identity = @(key);
    free(key);

    for (NSString *title in PLEntriesByTitle()) {
        if ([PLIdentityKeyForTitle(title) isEqualToString:identity]) return title;
    }
    return nil;
}

// --- opening a row from a URL -------------------------------------------------------------
//
// A Spotlight result for an entry, and any prefs:root=<title> URL, reach Settings as a
// continueUserActivity / openURLContexts on the scene delegate. Settings turns the root value
// into one of its own row identifiers through a fixed table, finds no row for a tweak title in it,
// and does nothing -- or shows the bare root list when the URL is what launched it.
//
// So the row is opened the way a tap opens it: through the list's collection view. Its delegate
// is SwiftUI's list coordinator, and -collectionView:didSelectItemAtIndexPath: there writes the
// selection with the observation SwiftUI needs to navigate. The push or detail fill that follows
// is the same one a tap produces, and the Navigation hooks substitute the pane into it as usual.
// The row has to be on screen first: the coordinator acts only on a cell it has realised.

NSString *PLRootListTweakTitleForURLString(NSString *string) {
    if (![string isKindOfClass:NSString.class]) return nil;
    NSRange colon = [string rangeOfString:@":"];
    if (colon.location == NSNotFound) return nil;
    NSString *scheme = [string substringToIndex:colon.location].lowercaseString;
    if (![scheme isEqualToString:@"prefs"] && ![scheme isEqualToString:@"app-prefs"]) return nil;
    NSString *rest = [string substringFromIndex:NSMaxRange(colon)];
    if (![rest.lowercaseString hasPrefix:@"root="]) return nil;
    NSString *value = [rest substringFromIndex:5];

    // The whole value first, since a title may itself contain '&'; then the value without a
    // trailing &path=..., which is how Apple's own URLs name a page inside a root entry.
    NSArray<NSString *> *titles = PLTweakTitles();
    NSString *decoded = value.stringByRemovingPercentEncoding ?: value;
    if ([titles containsObject:decoded]) return decoded;
    NSRange ampersand = [value rangeOfString:@"&"];
    if (ampersand.location != NSNotFound) {
        NSString *head = [value substringToIndex:ampersand.location];
        decoded = head.stringByRemovingPercentEncoding ?: head;
        if ([titles containsObject:decoded]) return decoded;
    }
    return nil;
}

// Settings' search resolves each result's URL to a row identifier, through two fixed tables that
// know nothing of a tweak's title; see PLHookSearchURLResolver in Tweak.xm for where this is
// called from. When neither table answered, a prefs:root=<title> URL naming an entry is given the
// identifier its injected row carries, so the search can find the row.
//
// Runs on whichever queue the search's completion handler is called on: it touches only the title
// list, which is built once and never changes, and the type metadata, which the runtime caches.
void PLRootListFillItemIdentifierForURL(void *result, id url) {
    if (!result || ![url isKindOfClass:NSURL.class]) return;
    const void *meta = PLSwiftTypeByMangledName(PLNames()->itemID);
    if (!meta) return;
    // A real result is left alone. Asked through the type's witnesses, the way Settings checks
    // it at the call site: on 18.6 this Optional marks none with 0xff in the tag byte (112), not
    // in byte 32 as the selection field does, so no fixed byte is right for both.
    if (!PLSwiftOptionalIsNone(result, meta)) return;

    NSString *title = PLRootListTweakTitleForURLString(((NSURL *)url).absoluteString);
    if (!title) return;

    uint32_t tag = PLSwiftEnumTagNamed(meta, kPLIdentifierCarrierCase);
    size_t size = PLSwiftTypeSize(meta);
    if (tag == UINT32_MAX || size == 0) return;

    // None holds no references, so the bytes are overwritten rather than destroyed first.
    memset(result, 0, size);
    PLSwiftStringInitialize(PLIdentityKeyForTitle(title).UTF8String, result);
    PLSwiftEnumInject(result, tag, meta);
    PLSwiftOptionalMarkSome(result, meta);
    PLRootLog(@"[search] %@ resolved to the row of %@", ((NSURL *)url).absoluteString, title);
}

// The root list's collection view: the one whose delegate is the list coordinator specialised
// on Settings' row identifier. Matched on that name rather than on position, so the search
// results list, which is a collection view too, is never taken for it.
static UICollectionView *PLFindRootCollectionView(UIView *view, int depth) {
    if (!view || depth > 40) return nil;
    if ([view isKindOfClass:UICollectionView.class]) {
        id delegate = ((UICollectionView *)view).delegate;
        if (delegate && [NSStringFromClass([delegate class]) containsString:@(PLNames()->listDelegate)]) {
            return (UICollectionView *)view;
        }
    }
    for (UIView *subview in view.subviews) {
        UICollectionView *found = PLFindRootCollectionView(subview, depth + 1);
        if (found) return found;
    }
    return nil;
}

// The root list and the navigation stack it is the root of.
//
// Searched through the view controllers rather than the windows: while another page is pushed,
// the root list's view is out of the window, and that is exactly when the stack has to be found
// to get back to it. Returns nil when the list has not been built yet.
static UICollectionView *PLFindRootListInController(UIViewController *controller, int depth,
                                                    UINavigationController **navigation) {
    if (!controller || depth > 30) return nil;
    if ([controller isKindOfClass:UINavigationController.class]) {
        UIViewController *root = ((UINavigationController *)controller).viewControllers.firstObject;
        UICollectionView *found = PLFindRootCollectionView(root.viewIfLoaded, 0);
        if (found) {
            *navigation = (UINavigationController *)controller;
            return found;
        }
    }
    UICollectionView *found = PLFindRootListInController(controller.presentedViewController, depth + 1, navigation);
    if (found) return found;
    for (UIViewController *child in controller.childViewControllers) {
        found = PLFindRootListInController(child, depth + 1, navigation);
        if (found) return found;
    }
    return nil;
}

static UICollectionView *PLRootCollectionView(UINavigationController **navigation) {
    *navigation = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            UICollectionView *found = PLFindRootListInController(window.rootViewController, 0, navigation);
            if (found) return found;
        }
    }
    return nil;
}

// Where the row for `title` sits in the current snapshot, or nil while the section has not been
// injected yet. `count` receives the number of rows in that section.
static NSIndexPath *PLModelIndexPathForTitle(PLRootContext *ctx, NSString *title, NSInteger *count) {
    if (ctx->itemID < 0 || !ctx->itemIDMeta) return nil;
    for (NSInteger s = 0; s < ctx->sectionCount; s++) {
        const void *section = PLSwiftArrayElement(ctx->snapshot, s, ctx->sectionStride);
        if (!section) continue;
        const void *items = (const uint8_t *)section + ctx->sectionItems;
        NSInteger n = PLSwiftArrayCount(items);
        for (NSInteger i = 0; i < n; i++) {
            const void *item = PLSwiftArrayElement(items, i, ctx->itemStride);
            if (!item) continue;
            if ([PLTitleForItemID(ctx, (const uint8_t *)item + ctx->itemID) isEqualToString:title]) {
                *count = n;
                return [NSIndexPath indexPathForItem:i inSection:s];
            }
        }
    }
    return nil;
}

// One attempt. YES when finished -- opened, already open, or not openable -- and NO when the list
// is not ready yet and the attempt should be repeated.
static BOOL PLTryOpenTweak(NSString *title) {
    UINavigationController *navigation = nil;
    UICollectionView *list = PLRootCollectionView(&navigation);
    if (!list) return NO;

    // Already showing: on the pushed stack, or in the detail column of an expanded split view.
    UIViewController *pane = PLPaneCache()[title];
    if (pane && [navigation.viewControllers containsObject:pane]) {
        if (navigation.topViewController != pane) [navigation popToViewController:pane animated:NO];
        PLRootLog(@"[url] %@ is already open", title);
        return YES;
    }
    UINavigationController *column = PLDetailColumn();
    if (pane && column.viewControllers.firstObject == pane) {
        if (column.viewControllers.count > 1) [column popToRootViewControllerAnimated:NO];
        PLRootLog(@"[url] %@ is already in the detail column", title);
        return YES;
    }

    // Another page is open on the stack the row pushes onto. Back to the list first, and the row is
    // selected on the next attempt, once SwiftUI has caught up with the pop.
    if (navigation.viewControllers.count > 1) {
        PLRootLog(@"[url] returning to the root list before opening %@", title);
        [navigation popToRootViewControllerAnimated:NO];
        return NO;
    }
    if (!list.window) return NO;

    PLRootContext ctx;
    if (!PLResolve(&ctx)) return NO;
    NSInteger rows = 0;
    NSIndexPath *indexPath = PLModelIndexPathForTitle(&ctx, title, &rows);
    if (!indexPath) return NO;

    // The model and the collection view are only assumed to line up section for section; checked
    // here, so a release where they do not selects nothing rather than someone else's row.
    if (list.numberOfSections != ctx.sectionCount ||
        [list numberOfItemsInSection:indexPath.section] != rows) {
        return NO;
    }

    [list scrollToItemAtIndexPath:indexPath
                 atScrollPosition:UICollectionViewScrollPositionCenteredVertically
                         animated:NO];
    [list layoutIfNeeded];

    id<UICollectionViewDelegate> delegate = list.delegate;
    if ([delegate respondsToSelector:@selector(collectionView:shouldSelectItemAtIndexPath:)] &&
        ![delegate collectionView:list shouldSelectItemAtIndexPath:indexPath]) {
        PLRootLog(@"[url] the list refused to select %@", title);
        return YES;
    }
    [list selectItemAtIndexPath:indexPath animated:NO scrollPosition:UICollectionViewScrollPositionNone];
    if ([delegate respondsToSelector:@selector(collectionView:didSelectItemAtIndexPath:)]) {
        [delegate collectionView:list didSelectItemAtIndexPath:indexPath];
    }
    PLRootLog(@"[url] selected %@ at %ld.%ld", title, (long)indexPath.section, (long)indexPath.item);
    return YES;
}

// The methods a pane receives a URL's parameters through.
@protocol PLURLHandling
@optional
- (void)handleURL:(NSDictionary *)parameters;
- (void)handleURL:(NSDictionary *)parameters withCompletion:(void (^)(void))completion;
@end

// "root=Title&path=A/B" as the dictionary Settings gives a pane. `title` replaces the root value,
// which may itself have been cut at an '&'.
static NSDictionary *PLURLParameters(NSString *url, NSString *title) {
    NSMutableDictionary *parameters = [NSMutableDictionary dictionary];
    NSString *query = [url substringFromIndex:NSMaxRange([url rangeOfString:@":"])];
    for (NSString *component in [query componentsSeparatedByString:@"&"]) {
        NSRange equals = [component rangeOfString:@"="];
        if (equals.location == NSNotFound || equals.location == 0) continue;
        NSString *value = [component substringFromIndex:NSMaxRange(equals)];
        parameters[[component substringToIndex:equals.location]] = value.stringByRemovingPercentEncoding ?: value;
    }
    parameters[@"root"] = title;
    return parameters;
}

// A later request replaces one still waiting for the list.
static NSUInteger gPLOpenGeneration = 0;
static const NSInteger kPLOpenAttempts = 40;
static const NSTimeInterval kPLOpenRetryInterval = 0.25;

// Hands the URL's parameters to the pane once it is on screen and done moving, which is what leads
// on to the page named by path. The push that puts it there may come after the row is selected.
static void PLDeliverURL(NSString *title, NSDictionary *parameters, NSUInteger generation, NSInteger attempt) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kPLOpenRetryInterval * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (generation != gPLOpenGeneration) return;
        UIViewController *pane = PLPaneCache()[title];
        if (!pane.viewIfLoaded.window || pane.transitionCoordinator) {
            if (attempt + 1 < kPLOpenAttempts) PLDeliverURL(title, parameters, generation, attempt + 1);
            return;
        }
        PLRootLog(@"[url] handing %@ to %@", parameters, title);
        if ([pane respondsToSelector:@selector(handleURL:withCompletion:)]) {
            [(id<PLURLHandling>)pane handleURL:parameters withCompletion:nil];
        } else if ([pane respondsToSelector:@selector(handleURL:)]) {
            [(id<PLURLHandling>)pane handleURL:parameters];
        }
    });
}

static void PLScheduleOpen(NSString *title, NSDictionary *parameters, NSUInteger generation, NSInteger attempt, NSTimeInterval delay) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (generation != gPLOpenGeneration) return;
        if (PLTryOpenTweak(title)) {
            // A URL with nothing but the root has nothing further to say to the pane.
            if (parameters.count > 1) PLDeliverURL(title, parameters, generation, 0);
            return;
        }
        if (attempt + 1 >= kPLOpenAttempts) {
            PLRootLog(@"[url] gave up opening %@", title);
            return;
        }
        PLScheduleOpen(title, parameters, generation, attempt + 1, kPLOpenRetryInterval);
    });
}

void PLRootListOpenURL(NSString *url) {
    NSString *title = PLRootListTweakTitleForURLString(url);
    if (!title) return;
    PLRootLog(@"[url] request to open %@", url);
    // Never inline: this is called from inside the scene delegate, and on a cold launch the list
    // does not exist yet. A launch takes a few seconds at most, which the attempts cover.
    PLScheduleOpen(title, PLURLParameters(url, title), ++gPLOpenGeneration, 0, 0);
}
