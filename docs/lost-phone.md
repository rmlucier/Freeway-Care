# Lost or replaced phone: one-page card

Print this and keep it with the board policy. Whoever has Supabase admin access (Roy) does steps 2–4.

## If a pastor's phone is lost or stolen
1. **Pastor:** tell Roy right away. Then use **Google Find My Device** (google.com/android/find) to lock it, or erase it if it's not coming back.
   - The app asks for fingerprint/face once it has been away for the pastor's chosen time (15 minutes by default), hides its screens from screenshots, and signing out wipes the phone's copy.
2. **Roy, Supabase → SQL editor (Freeway Care project):** end every session and turn off Claude for that pastor:
   ```sql
   -- replace with the pastor's email
   with p as (select id from auth.users where email = 'pastor@example.com')
   delete from auth.sessions where user_id = (select id from p);
   update public.mcp_tokens set revoked_at = now()
    where pastor_id = (select id from auth.users where email = 'pastor@example.com') and revoked_at is null;
   ```
   The phone can't sign back in, and any open session ends within an hour.
3. **Roy:** Authentication → Users → that pastor → **Send password recovery**, so they set a new password.
4. **Roy:** mint a new Claude code for them, and have them remove and re-add the connector in Claude.

## New phone
1. Install Freeway Care from the **latest** release link (Roy sends it). After that it updates itself.
2. Sign in with the new password. Orientation does not repeat. Turn on fingerprint, notification access, and calls again in **Setup**.

## What was on the phone
- A local copy of names, phones, and family dates for people assigned to that pastor (no prayer, no private notes. Those are only ever fetched behind the fingerprint).
- **No** message text, ever. (A topic such as "hospital" can wait on the phone until it syncs.) **No** giving data, ever.
- If the phone was unlocked when taken, tell the board chair within 72 hours (see the board policy, "Breach response").
