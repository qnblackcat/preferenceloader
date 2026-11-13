#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

// Makes PreferenceLoader entries findable from the search box at the top of Settings.
//
// From iOS 16 that box is a CoreSpotlight query, and the index behind it is built by
// PSCoreSpotlightIndexer from Apple's static manifests. An entry injected at runtime is in none
// of them, so it was never searchable. Each entry is indexed here the same way Settings indexes
// its own items, as prefs:root=<identifier>.
//
// Each element of `entries` is a dictionary with @"name" (the title shown in the results) and
// optionally @"identifier" (the root-list identifier the URL points at; the name is used when it
// is missing). Does nothing where the indexer is not there.
void PLIndexEntriesForSearch(NSArray<NSDictionary<NSString *, NSString *> *> *entries);

#ifdef __cplusplus
}
#endif
