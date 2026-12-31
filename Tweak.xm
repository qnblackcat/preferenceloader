#import <Preferences/Preferences.h>
#import <substrate.h>
#import <dlfcn.h>
#import <unistd.h>
#import <objc/message.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#import <ptrauth.h>
// jbroot(): see the note in prefs.xm. Resolves the install prefix at runtime, so the same build
// works on rootful, rootless and roothide.
#import <roothide.h>

#import "prefs.h"
#import "PLRootList.h"
#import "PLSearchIndex.h"
#import "PLSliderCell.h"
#import "PLCrashLog.h"

#define DEBUG_TAG "PreferenceLoader"
#import "debug.h"

/* {{{ Imports (Preferences.framework) */
// Weak (3.2+, dlsym)
static NSString **pPSTableCellUseEtchedAppearanceKey = NULL;
/* }}} */

/* {{{ UIDevice 3.2 Additions */
@interface UIDevice (iPad)
- (BOOL)isWildcat;
@end
/* }}} */

/* {{{ Locals */
static BOOL _Firmware_lt_60 = NO;
/* }}} */

static NSMutableArray *_loadedSpecifiers = nil;
static NSInteger _extraPrefsGroupSectionID = 0;

/* {{{ iPad Hooks
   Declared as its own %group around a second %hook rather than as a %group nested inside
   one: current logos rejects the nested form. Both groups are initialised with the same
   class substitution, so they still target whichever root controller %ctor resolved. */
%group iPad
%hook PrefsListController
- (NSString *)tableView:(UITableView *)view titleForHeaderInSection:(NSInteger)section {
	if([_loadedSpecifiers count] == 0) return %orig;
	if(section == _extraPrefsGroupSectionID) return _Firmware_lt_60 ? @"Extensions" : NULL;
	return %orig;
}

- (CGFloat)tableView:(UITableView *)view heightForHeaderInSection:(NSInteger)section {
	if([_loadedSpecifiers count] == 0) return %orig;
	if(section == _extraPrefsGroupSectionID) return _Firmware_lt_60 ? 22.0f : 10.f;
	return %orig;
}
%end
%end
/* }}} */

static NSInteger PSSpecifierSort(PSSpecifier *a1, PSSpecifier *a2, void *context) {
	NSString *string1 = [a1 name];
	NSString *string2 = [a2 name];
	return [string1 localizedCaseInsensitiveCompare:string2];
}

%hook PrefsListController
- (id)specifiers {
	bool first = (MSHookIvar<id>(self, "_specifiers") == nil);
	if(first) {
		PLLog(@"initial invocation for -specifiers");
		%orig;
		[_loadedSpecifiers release];
		_loadedSpecifiers = [[NSMutableArray alloc] init];
		#if SIMULATOR
		NSString *preferencesDirectory = @"/opt/simject/PreferenceLoader/Preferences";
		#else
		NSString *preferencesDirectory = jbroot(@"/Library/PreferenceLoader/Preferences");
		#endif
		NSArray *subpaths = [[NSFileManager defaultManager] subpathsOfDirectoryAtPath:preferencesDirectory error:NULL];
		for(NSString *item in subpaths) {
			if(![[item pathExtension] isEqualToString:@"plist"]) continue;
			PLLog(@"processing %@", item);
			NSString *fullPath = [preferencesDirectory stringByAppendingPathComponent:item];
			NSDictionary *plPlist = [NSDictionary dictionaryWithContentsOfFile:fullPath];
			if(![PSSpecifier environmentPassesPreferenceLoaderFilter:[plPlist objectForKey:@"filter"] ?: [plPlist objectForKey:PLFilterKey]]) continue;

			NSDictionary *entry = [plPlist objectForKey:@"entry"];
			if(!entry) continue;
			PLLog(@"found an entry key for %@!", item);

			if(![PSSpecifier environmentPassesPreferenceLoaderFilter:[entry objectForKey:PLFilterKey]]) continue;

			NSArray *specs = [self specifiersFromEntry:entry sourcePreferenceLoaderBundlePath:[fullPath stringByDeletingLastPathComponent] title:[[item lastPathComponent] stringByDeletingPathExtension]];
			if(!specs) continue;

			// But it's possible for there to be more than one with an isController == 0 (PSBundleController) bundle.
			// so, set all the specifiers to etched mode (if necessary).
			if(pPSTableCellUseEtchedAppearanceKey && [UIDevice instancesRespondToSelector:@selector(isWildcat)] && [[UIDevice currentDevice] isWildcat])
				for(PSSpecifier *specifier in specs) {
					[specifier setProperty:[NSNumber numberWithBool:1] forKey:*pPSTableCellUseEtchedAppearanceKey];
				}

			PLLog(@"appending to the array!");
			[_loadedSpecifiers addObjectsFromArray:specs];
		}

		[_loadedSpecifiers sortUsingFunction:(NSInteger (*)(id, id, void *))&PSSpecifierSort context:NULL];

		if([_loadedSpecifiers count] > 0) {
			PLLog(@"so we gots us some specifiers! that's awesome! let's add them to the list...");
			PSSpecifier *groupSpecifier = [PSSpecifier groupSpecifierWithName:_Firmware_lt_60 ? @"Extensions" : nil];
			[_loadedSpecifiers insertObject:groupSpecifier atIndex:0];
			NSMutableArray *_specifiers = MSHookIvar<NSMutableArray *>(self, "_specifiers");
			PLLog(@"_specifiers = %@", _specifiers);
			NSInteger group, row;
			NSInteger firstindex;
			if ([self getGroup:&group row:&row ofSpecifierID:_Firmware_lt_60 ? @"General" : @"TWITTER"]) {
				firstindex = [self indexOfGroup:group] + [[self specifiersInGroup:group] count];
				PLLog(@"Adding to the end of group %ld at index %ld", (long)group, (long)firstindex);
			} else {
				firstindex = [_specifiers count];
				PLLog(@"Adding to the end of entire list");
			}
			NSIndexSet *indices = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(firstindex, [_loadedSpecifiers count])];
			[_specifiers insertObjects:_loadedSpecifiers atIndexes:indices];
			PLLog(@"getting group index");
			NSUInteger groupIndex = 0;
			for(PSSpecifier *spec in _specifiers) {
				if(MSHookIvar<NSInteger>(spec, "cellType") != PSGroupCell) continue;
				if(spec == groupSpecifier) break;
				++groupIndex;
			}
			_extraPrefsGroupSectionID = groupIndex;
			PLLog(@"group index is %ld", (long)_extraPrefsGroupSectionID);

			// Settings search is a CoreSpotlight query; see PLSearchIndex.h.
			NSMutableArray *searchEntries = [NSMutableArray array];
			for(PSSpecifier *specifier in _loadedSpecifiers) {
				NSString *name = specifier.name;
				if(MSHookIvar<NSInteger>(specifier, "cellType") == PSGroupCell || [name length] == 0) continue;
				[searchEntries addObject:[NSDictionary dictionaryWithObjectsAndKeys:name, @"name", specifier.identifier ?: name, @"identifier", nil]];
			}
			dispatch_async(dispatch_get_main_queue(), ^{ PLIndexEntriesForSearch(searchEntries); });
		}
	}
	return MSHookIvar<id>(self, "_specifiers");
}
%end

/* {{{ iOS 18+ root list
   From iOS 18 the Settings root is a SwiftUI list and both classes hooked above are gone, so
   the specifier injection never runs. The entries are written into the SwiftUI model instead,
   as their own section at the bottom of the list. See PLRootList.h. */
%group RootList

%hook _TtC11SettingsApp24SettingsAppSceneDelegate

- (void)sceneDidBecomeActive:(id)scene {
	%orig;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		// The earliest point with a model worth watching: the section array is nil at scene
		// connect and keeps growing as the asynchronous providers report in. Installed without
		// a delay, because the rebuilds worth catching happen while the scene comes up.
		PLRootListInstallInjector();
	});
}

%end

%end
/* }}} */

/* {{{ Root list (iOS 27+)
   The app no longer has a scene delegate of its own to hook, and it publishes the whole list once
   while launching instead of rebuilding it as providers report in. The injector therefore has to be
   in place before the list is first drawn: a section added afterwards is not picked up. */
@interface ISBundleIdentifierIcon : NSObject
- (NSString *)bundleIdentifier;
@end

%group SidebarIcons

// Rows of the iOS 27 list name their icon instead of carrying it; see PLWriteIcon in PLRootList.m.
%hook ISBundleIdentifierIcon

- (id)imageForDescriptor:(id)descriptor {
	return PLRootListIconForBundleIdentifier([self bundleIdentifier]) ?: %orig;
}

%end

%end

static void PLInstallSidebarInjectorAtLaunch(void) {
	[NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification
	                                                object:nil
	                                                 queue:nil
	                                            usingBlock:^(NSNotification *notification) {
		if (objc_getClass("ISBundleIdentifierIcon")) {
			%init(SidebarIcons);
		}
		PLRootListInstallInjector();
	}];
}
/* }}} */

/* {{{ Switch defaults and slider cells (iOS 27+)
   A switch cell now prints its value under the label whenever that value is a string. A plist that
   gives the default as "1" rather than as a boolean, which old-style plists cannot avoid, therefore
   shows a stray 0 or 1 until the switch is first flipped. Turned into a boolean as the page is
   loaded, subpages included. Slider rows get the original cell back at the same point; see
   PLSliderCell.h. */
%group SwitchDefaults

%hook PSListController

- (NSMutableArray *)loadSpecifiersFromPlistName:(NSString *)name target:(PSListController *)target bundle:(NSBundle *)bundle {
	NSMutableArray *specifiers = %orig;
	NSUInteger converted = 0;
	for (PSSpecifier *specifier in specifiers) {
		if (specifier.cellType != PSSwitchCell) continue;
		id value = [specifier propertyForKey:@"default"];
		if (![value isKindOfClass:NSString.class]) continue;
		[specifier setProperty:@([value boolValue]) forKey:@"default"];
		converted++;
	}
	if (converted > 0) {
		PLRootListNote([NSString stringWithFormat:@"[switch] %@: %lu string default(s) converted",
		               name, (unsigned long)converted]);
	}
	NSUInteger sliders = PLRestoreSliderCells(specifiers, bundle);
	if (sliders > 0) {
		PLRootListNote([NSString stringWithFormat:@"[slider] %@: %lu row(s) back on the original cell",
		               name, (unsigned long)sliders]);
	}
	return specifiers;
}

%end

%end
/* }}} */

/* {{{ Keeping the pushed pane on screen
   Settings pushes a container for the selected row, then decides that an identifier it does not
   know leads nowhere, clears the selection and takes the container away again. These hooks
   substitute the pane into that push and refuse the removal that follows, while leaving a pop
   the user asked for alone. */
%group Navigation

// A pop the user asked for goes through the navigation bar first: the back button offers the
// item up for popping, and the interactive gesture drives the same path. Settings' own
// housekeeping calls popViewControllerAnimated: directly. Telling the two apart matters in both
// directions -- refuse too much and the pane cannot be left, refuse too little and it is taken
// away as soon as it appears.
static BOOL gPLUserAskedToPop = NO;

// When the pane was put on screen. Settings removes it almost immediately, so a removal is only
// refused for a moment afterwards.
//
// The expiry is the important half: a refusal that cannot expire would wedge navigation for good
// if a removal ever arrived by a route that does not look user-initiated, leaving rows that
// highlight and never open until Settings is restarted.
static CFTimeInterval gPLPaneShownAt = 0;
static const CFTimeInterval kPLRefusalWindow = 2.0;

// When the app last came back to the foreground. A page opened from a pane is only protected from
// the removal that follows a return, not from one shortly after the pane appeared: a tweak may
// close its own page in code at any time, and that must keep working.
static CFTimeInterval gPLReturnedAt = 0;

// Whether one of our panes is on this stack, at the top or below pages it opened.
static BOOL PLStackHasPane(UINavigationController *navigation) {
	for (UIViewController *controller in navigation.viewControllers) {
		if (PLRootListIsFilledContainer(controller)) return YES;
	}
	return NO;
}

// The housekeeping pop does not only follow the push. Leaving Settings with a pane open and coming
// back rebuilds the model, Settings re-resolves the destination for the selected row, still does
// not recognise the identifier, and pops -- the same removal as at push time, arriving however long
// the app spent in the background later. Measured from when the pane appeared, that pop is always
// past the window and is always allowed, which is what takes the user out of the pane on return.
//
// Returning to the foreground therefore reopens the window. It is not an extension of the window's
// length: the deadlock the expiry guards against stays bounded, because each reopening lasts the
// same two seconds. A back the user asks for is recognised by the navigation bar and the pop
// gesture, so it is unaffected either way.
static void PLReopenRefusalWindowOnForeground(void) {
	[NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillEnterForegroundNotification
	                                                object:nil
	                                                 queue:nil
	                                            usingBlock:^(NSNotification *notification) {
		gPLPaneShownAt = gPLReturnedAt = CACurrentMediaTime();
		PLRootListNoteForeground();
		PLRootListNote(@"[nav] foreground: reopened the refusal window");
	}];
}

#if DEBUG
// The stack as class names. A stack that keeps growing means the pushes land and something else
// hides them; one that never changes means the request never arrives.
static NSString *PLDescribeStack(UINavigationController *navigation) {
	NSMutableArray<NSString *> *names = [NSMutableArray array];
	for (UIViewController *controller in navigation.viewControllers) {
		[names addObject:NSStringFromClass(controller.class)];
	}
	return [names componentsJoinedByString:@" > "];
}
#endif

// An expanded split view fills its detail column by hosting the destination as a child view
// controller during SwiftUI's commit, so no UINavigationController method is called and none of
// the hooks below fire. The containment callback is the one UIKit event inside that commit, and
// the selection is already written by then, so reacting here swaps the column in the same frame
// rather than one frame late.
%hook UIViewController

- (void)didMoveToParentViewController:(UIViewController *)parent {
	%orig;
	if (parent) PLRootListFillDetailColumn();
}

%end

// Revealing a row is what moves the root list away from where the user left it, and it is animated,
// so the first frame is already wrong by the time anything outside CoreAnimation's commit could put
// it back. The scroll is dropped instead of corrected. Both entry points are guarded by a timestamp
// comparison that is false almost always, so this costs a load and a branch on an ordinary scroll.
%hook UIScrollView

- (void)setContentOffset:(CGPoint)offset animated:(BOOL)animated {
	if (PLRootListShouldRefuseScroll(self)) return;
	%orig;
}

- (void)scrollRectToVisible:(CGRect)rect animated:(BOOL)animated {
	if (PLRootListShouldRefuseScroll(self)) return;
	%orig;
}

%end

%hook UINavigationController

- (BOOL)navigationBar:(UINavigationBar *)bar shouldPopItem:(UINavigationItem *)item {
	gPLUserAskedToPop = YES;
	return %orig;
}

// Whether an object's class comes out of the SwiftUI framework. Matched by the class's home
// image rather than by name: the coordinator classes are generic Swift types whose mangled
// names shift between releases, while the framework they live in does not.
static BOOL PLIsSwiftUIObject(id object) {
	NSString *identifier = [NSBundle bundleForClass:[object class]].bundleIdentifier;
	return [identifier hasPrefix:@"com.apple.SwiftUI"];
}

// SwiftUI drives this stack through the UINavigationController delegate: its coordinator installs
// itself there and relies on the didShow callback to reconcile its record of the stack after each
// transition. A preference pane that makes itself the delegate and never restores it leaves
// SwiftUI waiting for a callback that never comes; from then on the model keeps resolving
// destinations while the stack no longer moves, and every row highlights without opening until
// Settings is relaunched. Hush's pane does this from its viewDidLoad. A delegate change that takes
// the slot from SwiftUI is therefore refused -- the pane loses transition callbacks it cannot be
// allowed to have.
- (void)setDelegate:(id)delegate {
	if (delegate && PLIsSwiftUIObject(self.delegate) && !PLIsSwiftUIObject(delegate)) {
		PLRootListNote([NSString stringWithFormat:@"[nav] refused delegate %@ over %@",
		                NSStringFromClass([delegate class]), NSStringFromClass([self.delegate class])]);
		return;
	}
	%orig;
}

- (void)pushViewController:(UIViewController *)controller animated:(BOOL)animated {
	// Substituted rather than filled afterwards: Settings builds an empty container with a
	// placeholder title for an identifier it cannot resolve, and swapping it for the real pane
	// here means one push with the right content and title from the first frame.
	//
	// Limited to the push that leaves the root list. The selection stays set while a pane is
	// open, so otherwise the hook fires again when that pane pushes a page of its own and
	// replaces it with a second copy of itself.
	UIViewController *pane = (self.viewControllers.count == 1)
		? PLRootListPaneForCurrentSelection() : nil;
	if (pane) {
		// UIKit raises if the same view controller is pushed twice, and an exception thrown out
		// of here lands in the middle of SwiftUI's update, leaving the stack half-changed.
		if ([self.viewControllers containsObject:pane]) {
			PLRootListNote([NSString stringWithFormat:@"[nav] pane %p is already on the stack; not substituting", pane]);
			pane = nil;
		} else {
			gPLPaneShownAt = CACurrentMediaTime();
			// A preference controller reaches its navigation stack through its root controller,
			// which in Settings is a PSRootController and therefore a navigation controller. A
			// pane built outside that hierarchy has none, and the messages it sends looking for
			// one arrive back at itself. Handing it the controller it is about to be pushed onto
			// gives it what Settings would have.
			[(PSViewController *)pane setRootController:(id)self];
			PLRootListNote([NSString stringWithFormat:@"[nav] substituting %@ %p (stack %lu)",
			                NSStringFromClass(pane.class), pane,
			                (unsigned long)self.viewControllers.count]);
		}
	}
	// Every push, not only the substituted ones: when navigation stops working, what Settings
	// still attempts is the part that cannot be seen from the tweak's own actions.
	PLRootListNote([NSString stringWithFormat:@"[nav] push %@%@ onto [%@]",
	                NSStringFromClass(controller.class),
	                pane ? @" [substituted]" : @"",
	                PLDescribeStack(self)]);
	@try {
		%orig(pane ?: controller, animated);
	} @catch (NSException *exception) {
		PLRootListNote([NSString stringWithFormat:@"[nav] push raised %@: %@",
		                exception.name, exception.reason]);
	}
}

- (UIViewController *)popViewControllerAnimated:(BOOL)animated {
	PLRootListNote([NSString stringWithFormat:@"[nav] pop (ours %d) from [%@]",
	                PLRootListIsFilledContainer(self.topViewController),
	                PLDescribeStack(self)]);
	if (!PLStackHasPane(self)) return %orig;

	BOOL interactive = self.interactivePopGestureRecognizer.state == UIGestureRecognizerStateBegan ||
	                   self.interactivePopGestureRecognizer.state == UIGestureRecognizerStateChanged;
	BOOL onPane = PLRootListIsFilledContainer(self.topViewController);
	BOOL expired = CACurrentMediaTime() - (onPane ? gPLPaneShownAt : gPLReturnedAt) > kPLRefusalWindow;
	if (gPLUserAskedToPop || interactive || expired) {
		gPLUserAskedToPop = NO;
		// The pane is not released here: that would run the tweak's own teardown, which not
		// every tweak survives. Panes are kept for the life of the process instead.
		return %orig;
	}

	PLRootListNote(@"[nav] refused to drop the filled pane");
	// SwiftUI treats the pop as done regardless, and rebuilding the root list scrolls it back to
	// the top. Taken here, while the list is still behind the pane, and written back over the next
	// few turns.
	PLRootListHoldRootScroll();
	return nil;
}

%end

%end
/* }}} */

/* {{{ Pages a pane opens (iOS 18+)
   SwiftUI's navigation controller overrides pushViewController:animated: and wraps every plain
   controller in a hosting controller of its own. Its record of the stack stops at the selected row,
   so it takes that wrapper for the row's destination, and the next time it re-evaluates -- a window
   tint change or a switch to dark mode is enough -- it replaces the page inside with what it
   resolved for the row. The entries borrow connectedHeadphone as their identifier, so what appears
   is Apple's headphones page.

   The pane itself is safe because the Navigation hooks put it on the stack without a wrapper. A page
   opened from a pane is pushed the same way here, by going past SwiftUI's override to
   UINavigationController's implementation. */
%group PanePages

%hook PLSwiftUINavigationController

- (void)pushViewController:(UIViewController *)controller animated:(BOOL)animated {
	// SwiftUI pushes its own destinations already wrapped; those stay its business.
	BOOL wrapped = [NSStringFromClass(controller.class) containsString:@"NavigationStackHostingController"];
	if (wrapped || !PLStackHasPane((UINavigationController *)self)) {
		%orig;
		return;
	}
	PLRootListNote([NSString stringWithFormat:@"[nav] pushing %@ without a SwiftUI wrapper",
	                NSStringFromClass(controller.class)]);
	struct objc_super target = { self, UINavigationController.class };
	((void (*)(struct objc_super *, SEL, UIViewController *, BOOL))objc_msgSendSuper)(
		&target, _cmd, controller, animated);
}

%end

%end
/* }}} */

/* {{{ Search results (iOS 18+)
   A Spotlight result for an entry arrives as a com.apple.corespotlightitem activity whose identifier
   is the indexed URL, prefs:root=<title> (see PLSearchIndex.h); a prefs:root=<title> link from
   anywhere else arrives as an openURLContexts. Settings maps the root value through a table of its
   own rows, finds no tweak there and ignores the request, so the entry is opened here instead. The
   scene delegate is SwiftUI's own AppSceneDelegate; anything not naming an installed entry goes to
   it untouched. */
%group SearchResults

// CSSearchableItemActionType and CSSearchableItemActivityIdentifier, spelled out so CoreSpotlight
// does not have to be linked.
static NSString *const kPLSpotlightActivityType = @"com.apple.corespotlightitem";
static NSString *const kPLSpotlightIdentifierKey = @"kCSSearchableItemActivityIdentifier";

// The URL naming an installed entry, or nil.
static NSString *PLTweakURLForActivity(NSUserActivity *activity) {
	if (![activity.activityType isEqualToString:kPLSpotlightActivityType]) return nil;
	NSString *url = activity.userInfo[kPLSpotlightIdentifierKey];
	return PLRootListTweakTitleForURLString(url) ? url : nil;
}

static NSString *PLTweakURLForContexts(NSSet<UIOpenURLContext *> *contexts) {
	for (UIOpenURLContext *context in contexts) {
		NSString *url = context.URL.absoluteString;
		if (PLRootListTweakTitleForURLString(url)) return url;
	}
	return nil;
}

%hook PLSwiftUISceneDelegate

// A result tapped while Settings is not running launches it with the request in the options.
// Settings is let come up as it would, and the entry is opened once the list is there.
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
	%orig;
	NSString *url = PLTweakURLForContexts(options.URLContexts);
	for (NSUserActivity *activity in options.userActivities) {
		if (url) break;
		url = PLTweakURLForActivity(activity);
	}
	if (url) PLRootListOpenURL(url);
}

- (void)scene:(UIScene *)scene openURLContexts:(NSSet<UIOpenURLContext *> *)contexts {
	NSString *url = PLTweakURLForContexts(contexts);
	if (!url) {
		%orig;
		return;
	}
	PLRootListOpenURL(url);
}

- (void)scene:(UIScene *)scene continueUserActivity:(NSUserActivity *)activity {
	NSString *url = PLTweakURLForActivity(activity);
	if (!url) {
		%orig;
		return;
	}
	PLRootListOpenURL(url);
}

%end

%end
/* }}} */

/* {{{ Settings' own search (iOS 18+)
   Settings keeps a search of its own above the root list, and turns each result's URL --
   prefs:root=<title> for an entry -- into a row identifier before showing it. It tries two fixed
   tables, the root/path query and then the URL fragment, and drops the result when neither knows
   the value ("Could not resolve primarySettingsListItemIdentifier"). A tweak's title is in neither,
   so the second lookup is wrapped: when it too comes back empty, the identifier of the entry's
   injected row is filled in (PLRootListFillItemIdentifierForURL).

   Both functions are internal to SettingsApp and stripped, so there is no symbol to name. The
   second one is found by its single call site, next to the log message above. That is also why
   this is not a %hookf: the function uses Swift's calling convention -- the URL arrives in x20 and
   the result is written through x8 -- which a %hookf replacement cannot declare. If the code
   around the message no longer has the expected shape, nothing is hooked and search behaves as it
   did before.

   Tapping a result does not go through the scene delegate: the search hands the result's URL
   straight to Settings' own URL router, which finds no route for a tweak's title and drops it
   ("Route provider ... discarded url"). The router is wrapped too, and a URL naming an entry is
   opened the way a link to it is (PLRootListOpenURL) instead of being routed. */

typedef void (*PLSearchURLResolverFn)(void *result __attribute__((swift_indirect_result)),
                                      const void *url __attribute__((swift_context)))
	__attribute__((swiftcall));
static PLSearchURLResolverFn PLOriginalSearchURLFallback;

// The URL value is a Swift Foundation.URL, passed indirectly: x20 points at it, and its one stored
// word is the bridged NSURL.
__attribute__((swiftcall))
static void PLSearchURLFallback(void *result __attribute__((swift_indirect_result)),
                                const void *url __attribute__((swift_context))) {
	PLOriginalSearchURLFallback(result, url);
	if (url) PLRootListFillItemIdentifierForURL(result, *(__unsafe_unretained id const *)url);
}

enum { kPLSearchScanWindow = 512 };  // instructions searched back from the message

static inline BOOL PLIsBL(uint32_t insn) { return (insn & 0xFC000000) == 0x94000000; }

static inline const uint32_t *PLBLTarget(const uint32_t *at) {
	int32_t imm26 = (int32_t)(*at << 6) >> 6;
	return at + imm26;
}

// `mov xd, xm`, the ORR alias. Returns the destination register, or -1.
static inline int PLMovDestination(uint32_t insn) {
	return (insn & 0xFFE0FFE0) == 0xAA0003E0 ? (int)(insn & 0x1F) : -1;
}

// The first instruction loading the message's address: an ADRP and an ADD on the same register.
static const uint32_t *PLFindAddressLoad(const uint32_t *code, size_t count, uintptr_t target) {
	for (size_t i = 0; i + 1 < count; i++) {
		uint32_t adrp = code[i];
		if ((adrp & 0x9F000000) != 0x90000000) continue;
		int64_t pages = (int64_t)((((adrp >> 5) & 0x7FFFF) << 2) | ((adrp >> 29) & 0x3));
		if (pages & (1 << 20)) pages -= (1 << 21);
		uintptr_t page = ((uintptr_t)&code[i] & ~(uintptr_t)0xFFF) + (uintptr_t)(pages << 12);
		if (page != (target & ~(uintptr_t)0xFFF)) continue;
		uint32_t add = code[i + 1];
		if ((add & 0xFFC00000) != 0x91000000) continue;  // ADD Xd, Xn, #imm12, unshifted
		if (((add >> 5) & 0x1F) != (adrp & 0x1F)) continue;
		if (page + ((add >> 10) & 0xFFF) == target) return &code[i];
	}
	return NULL;
}

// Walking back from the message, the call site reads, on 18.6:
//
//     mov  x8, <result>          mov  x20, <url>          bl   <first table>
//     ...  cmp w0, #1 ; b.ne     (the result is checked for none)
//     mov  x8, <result>          bl   <fallback>
//
// with x20 still holding the URL. Each part is checked, so an unrelated call is not taken for it.
// Settings' code, and the first instruction loading the address of one of its log messages.
typedef struct {
	const uint32_t *code;
	size_t count;
	const uint32_t *load;
} PLMessageSite;

static BOOL PLFindMessageSite(const char *message, PLMessageSite *site) {
	const struct mach_header_64 *image = NULL;
	for (uint32_t i = 0; i < _dyld_image_count(); i++) {
		const char *name = _dyld_get_image_name(i);
		if (name && strstr(name, "/Preferences.app/Preferences")) {
			image = (const struct mach_header_64 *)_dyld_get_image_header(i);
			break;
		}
	}
	if (!image) return NO;

	unsigned long textSize = 0, logSize = 0;
	const uint32_t *code = (const uint32_t *)getsectiondata(image, "__TEXT", "__text", &textSize);
	const char *logs = (const char *)getsectiondata(image, "__TEXT", "__oslogstring", &logSize);
	if (!code || !logs) return NO;
	const char *found = (const char *)memmem(logs, logSize, message, strlen(message));
	if (!found) return NO;

	site->code = code;
	site->count = textSize / sizeof(uint32_t);
	site->load = PLFindAddressLoad(code, site->count, (uintptr_t)found);
	return site->load != NULL;
}

static void *PLFindSearchURLFallback(void) {
	PLMessageSite site;
	if (!PLFindMessageSite("Could not resolve primarySettingsListItemIdentifier for '", &site)) return NULL;
	const uint32_t *code = site.code, *load = site.load;
	size_t count = site.count;

	const uint32_t *end = code + count;
	const uint32_t *lowest = load - code > kPLSearchScanWindow ? load - kPLSearchScanWindow : code + 2;
	for (const uint32_t *second = load - 1; second >= lowest + 32; second--) {
		if (!PLIsBL(*second) || PLMovDestination(second[-1]) != 8) continue;
		for (const uint32_t *first = second - 1; first >= second - 32; first--) {
			if (!PLIsBL(*first)) continue;
			if (PLMovDestination(first[-1]) != 20 || PLMovDestination(first[-2]) != 8) continue;
			BOOL checked = NO, urlKept = YES;
			for (const uint32_t *at = first + 1; at < second; at++) {
				if (*at == 0x7100041F && (at[1] & 0xFF00001F) == 0x54000001) checked = YES;  // cmp w0, #1 ; b.ne
				if (PLMovDestination(*at) == 20) urlKept = NO;
			}
			const uint32_t *fallback = PLBLTarget(second), *table = PLBLTarget(first);
			if (!checked || !urlKept || fallback == table) continue;
			if (fallback < code || fallback >= end) continue;
			return (void *)fallback;
		}
	}
	return NULL;
}

// The router: an instance method taking the URL indirectly in x0 and self in x20. The other
// argument registers are passed through untouched, in case a release adds parameters after the URL.
typedef void (*PLURLRouterFn)(const void *url, void *a1, void *a2, void *a3,
                              void *router __attribute__((swift_context)))
	__attribute__((swiftcall));
static PLURLRouterFn PLOriginalURLRouter;

__attribute__((swiftcall))
static void PLURLRouter(const void *url, void *a1, void *a2, void *a3,
                        void *router __attribute__((swift_context))) {
	// The URL value is a Swift Foundation.URL whose one stored word is the bridged NSURL.
	NSURL *value = url ? *(__unsafe_unretained NSURL *const *)url : nil;
	NSString *title = [value isKindOfClass:NSURL.class] ? PLRootListTweakTitleForURLString(value.absoluteString) : nil;
	if (!title) {
		PLOriginalURLRouter(url, a1, a2, a3, router);
		return;
	}
	PLRootListNote([NSString stringWithFormat:@"[search] routing %@ to its entry", value.absoluteString]);
	PLRootListOpenURL(value.absoluteString);
}

enum { kPLRouterScanWindow = 2048 };  // instructions searched back from the message for the entry

static inline BOOL PLIsPACIBSP(uint32_t insn) { return insn == 0xD503237F; }

// The router logs "Start (...) url: ..." near its top and "No route provider found for url ..."
// further down; the entry is the PACIBSP opening the function that holds both. On 18.6 the
// prologue moves self (x20) and the URL (x0) into callee-saved registers before its first call,
// and that is checked too, so an async function or another convention is left alone.
static void *PLFindURLRouter(void) {
	PLMessageSite start, missing;
	if (!PLFindMessageSite("Start (%s.%s) url: '", &start)) return NULL;
	if (!PLFindMessageSite("No route provider found for url '", &missing)) return NULL;
	if (missing.load <= start.load) return NULL;

	const uint32_t *lowest = start.load - start.code > kPLRouterScanWindow ? start.load - kPLRouterScanWindow : start.code;
	const uint32_t *entry = NULL;
	for (const uint32_t *at = start.load; at >= lowest; at--) {
		if (PLIsPACIBSP(*at)) {
			entry = at;
			break;
		}
	}
	if (!entry) return NULL;
	for (const uint32_t *at = start.load; at < missing.load; at++) {
		if (PLIsPACIBSP(*at)) return NULL;  // the second message is in another function
	}

	BOOL selfKept = NO, urlKept = NO;
	for (const uint32_t *at = entry + 1; at < entry + 24 && !PLIsBL(*at); at++) {
		if ((*at & 0xFFFFFFE0) == 0xAA1403E0) selfKept = YES;  // mov xd, x20
		if ((*at & 0xFFFFFFE0) == 0xAA0003E0) urlKept = YES;   // mov xd, x0
		if (*at == 0xB24403BD) return NULL;                     // orr x29, x29, #(1 << 60): async frame
	}
	return selfKept && urlKept ? (void *)entry : NULL;
}

static void *PLSignedFunction(void *code) {
#if __has_feature(ptrauth_calls)
	return ptrauth_sign_unauthenticated(code, ptrauth_key_function_pointer, 0);
#else
	return code;
#endif
}

// Both functions or neither. Each is found by a pattern, and two independent patterns both
// matching on a build is what says that build is laid out like 18.6. One alone is not trusted:
// it may be an unrelated function that happens to fit, and hooking that with the wrong
// signature is how a pattern turns into a crash.
static void PLHookSettingsSearch(void) {
	void *fallback = PLFindSearchURLFallback();
	void *router = PLFindURLRouter();
	if (!fallback || !router || fallback == router) {
		PLRootListNote([NSString stringWithFormat:@"[search] not hooked (URL fallback %p, URL router %p); "
		                                          @"Settings' search will not list entries", fallback, router]);
		return;
	}
	MSHookFunction(PLSignedFunction(fallback), (void *)&PLSearchURLFallback, (void **)&PLOriginalSearchURLFallback);
	MSHookFunction(PLSignedFunction(router), (void *)&PLURLRouter, (void **)&PLOriginalURLRouter);
	PLRootListNote([NSString stringWithFormat:@"[search] URL fallback hooked at %p, URL router at %p", fallback, router]);
}
/* }}} */

// Whether TweakPrefs, an app that opens the same entries on its own, was told to keep them out of
// Settings. Ignored once the app is gone, or there would be no way left to reach the entries.
static BOOL SettingsEntriesTurnedOff(void) {
	if (access(jbroot("/Applications/TweakPrefs.app"), F_OK) != 0) return NO;
	return CFPreferencesGetAppBooleanValue(CFSTR("HideFromSettings"), CFSTR("com.qn.tweakprefs"), NULL);
}

%ctor {
	PLCrashLogInstall();
	PLRootListNote([NSString stringWithFormat:@"ctor in %@", NSBundle.mainBundle.bundleIdentifier]);

	// Before any hook is installed, so that Settings runs as if this tweak were not there.
	if (SettingsEntriesTurnedOff()) {
		PLRootListNote(@"entries are turned off in TweakPrefs; nothing hooked");
		return;
	}

	// Only the two real root list controllers. Upstream also falls back to PSGGeneralController,
	// which on iOS 18 and later is every launch, and puts the entries inside General; the root
	// list injector places them at the bottom of the base Settings list instead.
	Class targetRootClass = objc_getClass("PSUIPrefsListController");
	if (targetRootClass == Nil) {
		targetRootClass = objc_getClass("PrefsListController");
	}
	PLLog(@"targetRootClass = %s", targetRootClass ? class_getName(targetRootClass) : "(none)");
	// Nothing to substitute when the class is gone, and %init on Nil would register hooks that
	// can never fire.
	if (targetRootClass != Nil) {
		%init(PrefsListController = targetRootClass);
	}

	// Gated on the class rather than on a version number: a version check cannot notice Apple
	// moving or renaming the scene delegate, an objc_getClass probe can.
	PLRootListNote([NSString stringWithFormat:@"targetRootClass = %s",
	               targetRootClass ? class_getName(targetRootClass) : "(none)"]);
	BOOL sidebar = PLRootListUsesSidebarModel();
	if (sidebar || objc_getClass("_TtC11SettingsApp24SettingsAppSceneDelegate")) {
		if (sidebar) {
			PLRootListHookMutations();
			PLInstallSidebarInjectorAtLaunch();
			%init(SwitchDefaults);
		} else {
			%init(RootList);
		}
		%init(Navigation);
		// SwiftUI is linked by Settings, so the class is already there. If a release renames it, pages
		// go back to being wrapped, and nothing else is affected.
		Class swiftUINavigation = objc_getClass("SwiftUI.UIKitNavigationController");
		if (swiftUINavigation != Nil) {
			%init(PanePages, PLSwiftUINavigationController = swiftUINavigation);
		}
		PLRootListNote([NSString stringWithFormat:@"SwiftUI navigation class %@",
		               swiftUINavigation ? @"found" : @"missing"]);
		// Without it, search results go back to opening the bare root list, as before.
		Class swiftUISceneDelegate = objc_getClass("SwiftUI.AppSceneDelegate");
		if (swiftUISceneDelegate != Nil) {
			%init(SearchResults, PLSwiftUISceneDelegate = swiftUISceneDelegate);
		}
		PLHookSettingsSearch();
		PLReopenRefusalWindowOnForeground();
		PLRootListNote(@"root list injector installed");
	}

	_Firmware_lt_60 = kCFCoreFoundationVersionNumber < 793.00;
	if(targetRootClass != Nil && [UIDevice instancesRespondToSelector:@selector(isWildcat)] && [[UIDevice currentDevice] isWildcat])
		%init(iPad, PrefsListController = targetRootClass);

	void *preferencesHandle = dlopen("/System/Library/PrivateFrameworks/Preferences.framework/Preferences", RTLD_LAZY | RTLD_NOLOAD);
	if(preferencesHandle) {
		pPSTableCellUseEtchedAppearanceKey = (NSString **)dlsym(preferencesHandle, "PSTableCellUseEtchedAppearanceKey");
		dlclose(preferencesHandle);
	}
}
