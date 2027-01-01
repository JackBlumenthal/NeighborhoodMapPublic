# NeighborhoodMap

One neighborhood map per household, on two iPhones. Tap a house, say who lives there, add stories. What one of you changes shows up for the other.

Make one for your own town by changing four lines.

## Make one for your town

You need a Mac with Xcode 26 or later, an iPhone on iOS 17 or later, and a paid Apple Developer account, which Apple requires for iCloud sharing.

1. Press **Fork** at the top of this page.
2. In your fork, open [`MyTown.xcconfig`](MyTown.xcconfig), press the pencil, change the four lines, and commit:

   | Line | What it is | Example |
   | --- | --- | --- |
   | `APP_NAME` | The name under the app's icon | `AustinMap` |
   | `MAP_HOME` | Where your map is centered: a zip code, or a town and zip code | `78704` |
   | `MAP_RADIUS_MILES` | How many miles around home the map covers, or `0` for no limit | `2` |
   | `APP_ID` | A name nobody else uses | `com.yourname.austinmap` |

3. On your Mac, clone your fork and open `NeighborhoodMap.xcodeproj`. The project file keeps this name whatever you call your app. Nobody using the app sees it.
4. Put it on your phone with the steps in [Put it on the first phone](#put-it-on-the-first-phone).

When you set up your household, leave the address blank to use `MAP_HOME`, or type a street address or zip code. The map opens there and a green circle shows how far it reaches. Houses you've already labelled stay in reach even if they are outside the circle, and you can still search for a place beyond it.

### Keep your address private

A fork of a public repository is public too, so don't put your street address in `MyTown.xcconfig`. There are two better places for it:

- Type it in the app when you set up. It is kept only on your phone and in your household's iCloud.
- Or make a file called `MyTown.private.xcconfig` next to `MyTown.xcconfig` on your Mac, holding a line such as `MAP_HOME = 12 Oak Street, Austin TX 78704`. Git ignores that file, and anything in it wins. The address does end up inside the app you build, so only give that build to people who may know it.

## Households

- The app opens on the household's home page: a picture of your street, search, who is in the household, birthdays coming up and the latest story.
- The **head of household** starts the map. It is kept in their own iCloud, and only they can invite or remove someone.
- The **spouse/partner** joins from an invitation. Both see and edit everything. The partner can leave at any time.
- A household has two people at most. Apple's invitation sheet allows more, so the app takes the extra invitations back when it closes.
- Whoever leaves or is removed keeps a copy, and can start their own household with it or start over.
- **Children** are added with a name and date of birth, from the home page or Settings. The age is worked out each day and never stored. They have no account, don't count toward the two people, and aren't synced to Contacts or Calendar. Each is a `person` record whose house is `household`, so older versions ignore it.
- Someone who already has a map is asked before joining another household, because their houses are added to it.
- Every household has its own map. No household can see another's.
- Either of you can change the home address in **Settings**. The map opens there. Houses you've labelled are never moved by it.
- The household's name, address and place are one record, `household`, using fields that already existed. It needs no change in the CloudKit Console.

## Put it on the first phone

1. Open `NeighborhoodMap.xcodeproj`.
2. Click the blue NeighborhoodMap icon at the top left, then the NeighborhoodMap target, then **Signing & Capabilities**.
3. Under Signing, choose your paid team. If it isn't listed, add your Apple Account in Xcode > Settings > Accounts.
4. Under iCloud, check that CloudKit is ticked and that the container named `iCloud.` followed by your `APP_ID` is ticked. If it is missing or red, press the refresh arrow, or **+** to add that exact name.
5. Plug in the iPhone, pick it at the top of the window, and press the Run triangle. If the phone asks, turn on Developer Mode in Settings > Privacy & Security.
6. Add one house.

## Put it on your partner's phone

1. Plug in their iPhone and press Run again.
2. On the first phone, tap **Invite to household** on the home page. Set it so people you invite can make changes, and text them the invitation.
3. They tap the link on their iPhone. If they already added houses, the app asks first, then adds them to the shared map.

Each phone must be signed in to its own iCloud account.

## Ages

- A birth year is enough to show someone's age under **Who lives here**. The month and day are optional.
- With only a year, it is the age they turn this year, so it can be one too high until their birthday.
- Someone with only a year isn't in the birthday list or in Calendar, and the year isn't sent to Contacts, which can't hold one by itself. It is stored as `2013` in the existing birthday field. Builds before 5 show no birthday for them and leave the year alone.

## How fast it syncs

- An edit is sent about a quarter of a second after you make it.
- While the app is open, it checks for news every two seconds as long as either of you is making changes. After a quiet minute it checks every 30 seconds to save battery. Apple also sends it an alert when something changes, so the first edit after a quiet spell usually arrives quickly, but it can take up to 30 seconds.
- A phone with the app closed catches up when the app opens.
- With no signal, edits are kept and sent once there is one. Edits to different details of the same person both survive. If you both change the same detail, the one that reaches iCloud last wins. Deleted things stay deleted.

## Deleting your account

**Settings > Delete account**, at the bottom. It explains what happens and offers a backup first.

- **Head of household:** the map is deleted from their iCloud and sharing ends. The partner keeps the copy on their phone.
- **Partner:** they leave the household, and any older map of their own is deleted. The household's map stays, with what they added.
- iCloud goes first, then the phone. If iCloud can't be reached, nothing is deleted. If the app closes partway, it asks what to do when it opens again.
- Contacts are never deleted.
- If a map disappears from iCloud, another phone on the same account asks before putting it back.

## Contacts and Calendar (optional)

Both switches are off to begin with. Turn them on in **Settings**, from the home page or the gear on the map. Each phone has its own switches, and iOS asks for permission the first time.

- **Sync with Contacts:** names, phone numbers and birthdays stay the same in both places. Anyone with a phone number gets a contact. If you already have a contact with the same first name and the same number or street, the app uses that one.
- **Sync birthdays with Calendar:** birthdays go in their own calendar, named after the app. Move one there and the map follows. People synced with Contacts are left out, because Apple's own Birthdays calendar already shows them.
- If both sides change, the map wins. An empty box never erases the other side.
- The app never deletes a contact. If you delete a contact or a birthday event yourself, the person stays on the map and it isn't added again.
- What syncs in from Contacts goes on the shared map, so the other phone sees it.
- Notes and photos in Contacts are not synced.

## Good to know

- Apps installed this way stop opening when the signing profile expires, up to a year later. Plug in and press Run to renew. Your map stays.
- If the head of household stops sharing, the partner's phone keeps a copy but no longer updates.
- TestFlight uses a separate iCloud database. When the TestFlight build replaces one installed from Xcode, the houses on that phone are copied over, but make a backup file first anyway, and share the map again. If you ever add a new field in `Items.swift`, deploy the schema to Production in Apple's CloudKit Console before uploading.
- `APP_ID` also names the iCloud storage. Changing it later starts an empty map, so make a backup file first.

## Where things are

- `MyTown.xcconfig`, `Core/Town.swift`: the settings for your town, and the circle
- `Core/MapStore.swift`: saving and syncing
- `Core/Membership.swift`, `iCloud/HouseholdMembers.swift`: the two roles, and who is in the household
- `Core/Items.swift`, `Core/Logic.swift`: what gets stored, names and birthdays
- `iCloud/ICloud.swift`: talking to iCloud, invitations
- `Core/Companion.swift`: the rules for Contacts and Calendar
- `Apple/`: talking to Contacts and Calendar
- `Screens/`: the home page, setting up, the map, a house, search, settings, colors
- `Tests/Household.swift`: checks that maps survive updates, joining, leaving, backups and deleting an account. How to run it is at the top of the file.

## License

[MIT](LICENSE). Use it, change it and share it, as long as the copyright notice stays.
