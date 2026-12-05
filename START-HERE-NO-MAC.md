# NO MAC? Build Blobo for FREE on GitHub (from Windows)

GitHub lends a free Mac to public projects. It builds your app, runs the tests, and takes
screenshots, and you read the result in your web browser. No Xcode, no Mac, no cost.

What you CAN do this way: find and fix every build error, run the tests, and SEE what the app looks like.
What you CAN'T do this way: tap around in the app or put it on your iPhone. (That needs a Mac or the $99
Apple Developer account later. See the bottom of this page.)

---------------------------------------------------------------------------
## STEP 1: Make a free GitHub account
---------------------------------------------------------------------------
Go to github.com and sign up.

## STEP 2: Make a new repository
---------------------------------------------------------------------------
1. Click **+** (top right) > **New repository**.
2. Name: `globo`.
3. Choose **Public** (this is what makes the Mac free and unlimited).
   - Public means anyone can read your code. That's fine: there are no secrets in it. NEVER upload
     passwords or keys. (Private repos only get a small free amount, around 200 Mac minutes a month.)
4. Tick **Add a README file**. Click **Create repository**.

## STEP 3: Upload the files
---------------------------------------------------------------------------
1. On your computer, unzip `globo.zip` so you have a normal folder.
2. In your new repository click **Add file > Upload files**.
3. Open the unzipped `globo` folder and drag in **everything inside it**
   (all the numbered folders, `project.yml`, `.gitignore`, and the `.github` folder).
   - Don't drag the outer `globo` folder itself, drag what is INSIDE it.
   - GitHub only takes about 100 files per upload. If it complains, upload in two or three batches.
4. Scroll down and click **Commit changes**.

If the hidden `.github` folder won't upload: click **Add file > Create new file**, type the name
`.github/workflows/build.yml` (typing the slashes makes the folders), paste in the contents of that file
from the zip, and click **Commit changes**.

## STEP 4: Watch it build
---------------------------------------------------------------------------
1. Click the **Actions** tab at the top. Click "I understand my workflows, go ahead and enable them" if asked.
2. You'll see a run called **Build, test and screenshots**. Click it. A yellow dot means it's working
   (it takes about 5 to 15 minutes). Green tick = success. Red X = errors to fix.
3. Click the finished run, then scroll to the **Summary** at the bottom of the page.

## STEP 5: Send me the errors
---------------------------------------------------------------------------
1. In the Summary, find **Build errors (paste these to Claude)**. Copy that whole box.
2. Paste it into our chat. I'll send back fixed files.
3. To apply a fix: on GitHub open the file, click the **pencil** icon, select all, paste the new code,
   click **Commit changes**. The build starts again by itself.
4. Repeat until the run is green. (Expect a few rounds. I wrote this code without being able to compile it.)

## STEP 6: Look at your app
---------------------------------------------------------------------------
When the run is green, scroll to the bottom of the run page, find **Artifacts** > **results**, and download it.
Inside `shots` you'll find pictures of the app: the first-time screen and all 4 tabs (with demo data).
Send me screenshots or tell me what looks wrong and I'll fix the design.

---------------------------------------------------------------------------
## LATER: putting it on your own iPhone
---------------------------------------------------------------------------
The free build can't install on a phone, because phone apps must be signed by Apple. When you're ready:
1. Join the **Apple Developer Program** ($99/year) from your iPhone or computer.
2. I'll add the signing and TestFlight upload to this same GitHub build, and you install the app from
   TestFlight on your iPhone. Still no Mac needed, but the signing setup is fiddly, so we'll do it together.

Billing tests, the cloud setup (Supabase, Google) and the legal review are all in `START-HERE.md`
and `6-Docs/TODO.txt`. Do the build steps above first.
