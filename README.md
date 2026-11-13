### Changes in this fork ###
* **Search support:** your tweaks now show up when you search in Settings and in the SpringBoard Spotlight.
* **Why it was missing:** since iOS 16, Settings search reads a Spotlight index that Apple builds only from its own built-in pages. Tweak entries are added at runtime, so they were never in it.
* **What changed:** at launch, each tweak entry is now added to that index, the same way Settings adds its own pages. Tapping a result opens the tweak's page (`prefs:root=<identifier>`, see `PLSearchIndex.m`).
* **Tested on:** iOS 16.3.1 and 17.1.1. iOS 15 should work in theory but is untested. iOS 18 uses the same code but is untested, and tapping a result there may not open the tweak's page.

---
This is a drop-in replacement for Thomas Moore's PreferenceLoader project.
I personally found this necessary, as there were various things about the existing PreferenceLoader I did not like.

### Complaints about the Original ###
* unnecessary hooking
 * <tt>+[NSData initWithContentsOfFile:]</tt>
 * <tt>-[NSBundle pathForResource:ofType:]</tt>
 * <tt>-[PSSpecifier setupIconImageWithPath:]</tt>
* Due to the way PreferenceLoader was implemented (intercepting the toplevel settings plists as they were read from disk and inserting our data directly into them (!)) it had certain filenames hardcoded, such as Settings-(iPhone|iPod).plist, and wouldn't work for other devices.
* Due to the broad hooks above, all sorts of things that don't need to be intercepted are. Every resource path calculated from a bundle gets extra checks tacked onto it, and every NSData-read-from-file gets a filename check.
* Its current lack of compatibility with iPhoneOS 3.2 and the iPad (relies on a removed ivar, and Settings-Wildcat.plist is not processed.)

### What this Replacement offers ###
* source availability
* error recovery (loading a bad bundle results in a simple "There was an error loading ..." instead of a blank preferences panel)
* cleaner design
* iPhoneOS 3.2 and iPad compatibility.

### License ###
PreferenceLoader is made available under the provisions of the GNU Lesser General Public License (LGPL), version 3.
