PC Care 1.21.22

A small window that lists every device on this PC with its current driver, asks
Windows Update for driver updates, installs only the ones you pick, checks the
health of the disks, the battery and the memory, and writes a full report.

Run it: double-click "PC Care.cmd", or PCCare.exe once you build it.
No console is left open, and nothing is installed on the PC.

The exe stands alone. The whole script is inside it, so PCCare.ps1 does not
need to sit next to it. The .cmd and the .ps1 are still there if you prefer to
run without building.

What is new in 1.21.22
- Every sentence that takes a number was read again, in both languages, and
  rewritten so it stays right whatever the number is. A count now sits in a
  label - "Devices: 4", "Updates waiting: 2", "Files deleted: 3" - instead of
  inside a noun that has to agree with it, which is what produced "1 devices"
  and "4 file(s)".
- The Arabic count sentences were rewritten the same way, in the same voice as
  the rest of the window, so no Arabic sentence depends on whether the number
  is 3 or 30.
- The backup note and the HTML report now carry the name PC Care instead of
  the old Arabic name of the tool.

What is new in 1.21.20
- Build machine only: the sample battery and the sample startup list now reach
  the background process that builds the health screen, so they can actually be
  photographed. Nothing changes for a normal run.
- Build machine only: the health picture can be scrolled down by a set amount,
  so a card below the fold is photographed instead of assumed.

What is new in 1.21.19
- The startup list is named: the first five programs that start with the PC,
  each with its publisher and whether it is enabled or turned off, and how many
  more there are. Whether a program is enabled comes from the same place Task
  Manager gets it. The program does not say which ones are safe to turn off:
  that is your call, and it is made in Task Manager.
- The battery card shows the time Windows estimates is left, in minutes. When
  Windows is not reporting an estimate the card says so; it never shows a zero
  in place of an unknown.

What is new in 1.21.18
- The maintenance repair and the Windows Update repair now take a restore
  point first, and check that it really exists: Windows is asked whether
  System Protection is on, the point is created, and the list of points is
  read again to confirm a new one appeared.
- If no point can be made, the program says so in Windows' own words and asks
  before running the repair anyway. The answer is No unless you say otherwise,
  and nothing runs if you say No.
- The repair never assumes a checkpoint exists when it does not.

What is new in 1.21.17
- The undo has a button of its own on the Devices card, and it is only there
  when there is something to undo: the record has a line, the backup folder it
  used is still there, and the package is in it. When it has done its job the
  line is spent and the button goes away again. The right-click item is still
  there as a second route.
- The build machine can write a made-up install record so the button can be
  photographed in the state a real user sees.

What is new in 1.21.16
- A driver install can be undone. Right-click a device and choose "Undo the
  last driver install": it asks first, then puts the driver that was there
  before back with Windows' own pnputil, using the package the backup already
  holds. It then reads the device to see whether the version really went back,
  instead of trusting the command's exit code.
- The program now keeps a record of the driver installs it makes itself: which
  device, which version went on, which version was there before, and the backup
  folder that install used. That record is what the undo reads.
- It only knows about installs it made itself. With no record yet it says so
  instead of suggesting nothing was ever installed, and when the backup folder
  it needs is gone it names the folder it looked for.

What is new in 1.21.15
- After a language change the version label stays in the header where it
  belongs. It was the last piece of that row still placed from the language the
  window was built in, so switching put it past the edge of the window and
  under the badge.
- The device and update tables are re-measured after a switch, so the columns
  are as wide as they are in a window that started in that language.
- The build machine can force a disk wear value for a photograph, and the
  printed number, the details line and the bar all show the same value.

What is new in 1.21.14
- Changing the language now turns the whole window round, not only its words.
  Before, switching out of Arabic left English text in a right-to-left layout:
  the tabs stayed reversed, "Show:" read ":Show", and a sentence whose count
  belongs at the front showed the number at the end. The direction is now
  re-applied every time the language changes, the same way it is applied when
  the window opens.
- The column of tick boxes in the update list has a header wide enough to read
  it, and the header follows a language change.
- The right-click hint is short enough to fit its line instead of being cut
  off mid-sentence.
- The disk wear bar is coloured by how worn the disk is, so a nearly worn-out
  drive no longer draws as a healthy full bar. The build machine can force a
  wear value so that colour can be photographed.

What is new in 1.21.13
- An empty device list is no longer treated as a success. Every Windows read
  that comes back empty is asked again, and the log now says how long each one
  took and how many times it was asked, so an empty answer in 40 milliseconds
  and an empty answer after six seconds can be told apart.
- When the list is empty, the card says which of the four reads failed, in
  words, instead of showing a blank table. It only says "Windows answered, but
  with no devices at all" when all four actually answered.
- The window is no longer held shut while Windows catches up. It opens with the
  reason on screen, a timer asks again in the background, and the "Ask again"
  button in the card asks immediately.
- A failed read records its error code in hex and the error id, and when a read
  comes back empty the log also carries any failed WMI operation Windows
  recorded in the last five minutes. The log starts with the program's own
  conclusion about which read was to blame.
- "Fix the safe things" no longer switches back on a device you turned off. A
  disabled device is a choice, not a fault: it is not counted as a problem, the
  safe fix leaves it alone and says so, and a device that is not connected is
  left alone the same way.
- The automatic update check now only looks. It asks GitHub for the newest
  version and stops there; nothing is downloaded or installed by itself. The
  Download update button downloads the release, checks the checksum, and asks
  before installing, with No as the default.
- The Devices header no longer breaks when the language is changed: the list is
  built and renamed from one list of columns, so the Provider column stays.

What is new in 1.21.12
- The line under the tabs stops calling every unusual device a fault. It now
  gives three counts, each shown only when it is not zero: devices Windows
  reports as faulty, devices that are turned off, and devices that are not
  reporting a status. A device that is switched off on purpose, or one Windows
  will not report on, is no longer counted as "needs attention" - but it is
  still a number he can see, so nothing disappears from the headline.
- The row words match: a turned-off device says "Turned off", a device Windows
  will not report on says "Not reporting". A real fault still says "Needs
  attention".
- The line under the status strip no longer repeats the one above it: before a
  scan it stays empty, and it fills with the update count when a scan finishes.
- The build machine can photograph the headline with all three counts in it
  ("-RenderSampleDevices"), using four clearly labelled sample devices.

What is new in 1.21.11
- The line under the status strip no longer repeats the one above it: before a
  scan it stays empty, and it fills with the update count when a scan finishes.

What is new in 1.21.10
- When no devices can be read, the list is replaced by a sentence in the card
  instead of five column headers over nothing, and the status line under the
  window carries the reason in one short line that fits.
- The status line is wider, so a long sentence is read instead of cut.
- A long machine name ends in an ellipsis inside its pill, and the whole name is
  on the tooltip.

What is new in 1.21.9
- The build machine can now photograph the empty screen: "-RenderEmptyDevices"
  answers the device read with nothing at all, through the same state the screen
  reads, so the empty state is drawn by the real code instead of being described.
- The pictures now contain the whole window's content, including the status line
  at the bottom, which every earlier picture cut off: the window is drawn with
  no frame, so the picture is exactly the client area.

What is new in 1.21.8
- If the device list comes back empty, the screen now says which Windows query
  came back empty and why, and the log carries the same sentence. It no longer
  says "No devices read yet" as if nothing had been tried.
- The device list is asked three times, with a short wait between tries, and the
  driver records twice: Windows Management answers slowly for a few seconds
  after a logon, and one silent failure used to leave the whole screen empty.
- The machine questions record whether Windows answered them, so the log always
  says whether Windows Management was working in that run.

What is new in 1.21.7
- The Arabic header now really turns round. The previous build asked the header
  panel to mirror itself, and a panel has no such property, so nothing moved and
  the version label was pushed off the left edge on top of the badge. The
  positions are now worked out from the header's own width, and there is a test
  for that arithmetic.
- A card that draws its facts in groups no longer prints the same facts a second
  time underneath them, which is why the Windows block appeared twice under one
  disk.
- The banner at the top of the health screen has room for an Arabic heading and
  the line under it, so the two no longer touch.

What is new in 1.21.6
- The direction marks that keep a number or a Latin name in place inside an
  Arabic sentence were being drawn by this window as small empty boxes, one on
  each side of every number. That is what made the version in the header, the
  summary line under the tabs and the section headings look like they were
  printed on top of themselves. They are now invisible marks that do the same
  job, and no line in the Arabic window carries a box any more.
- The Arabic header turns round with the rest of the window: the logo and the
  name on the right, the machine name on the left. The version has its own
  place at the end of the line instead of sharing the sentence's band.
- Text that is meant to sit on the right now really sits on the right in
  Arabic: card titles, the summary line, the status line and the section
  headings were all being pushed to the left.
- A list's last column now takes whatever space is left, so its heading is no
  longer cut off at the window edge in Arabic.

What is new in 1.21.5
- Arabic: the gap between an Arabic word and a Latin one ("إصلاح Windows Update")
  could be swallowed by the text reordering and the two words ran into each
  other. The gap is now written as a no-break space, which the reordering does
  not move.
- The Health screen starts its own first check even when it is drawn inside the
  window instead of its own, so it can no longer sit empty, and while the
  numbers are being read it says so instead of showing an empty pane.
- The build machine's render now waits for the health report before it takes the
  picture, says plainly when the report never arrived instead of saving an empty
  one, paints the picture the way the window looks on a screen, and measures the
  edges of every picture so an unpainted strip can be told from a plain one.

What is new in 1.21.4
- A hidden mode for a build machine, not for you: "-Mode Render" draws every tab
  of the real window to PNG files and exits, in English or Arabic. It exists so
  the window can be photographed by the machine that builds it, with nobody
  sitting in front of it. Running the program normally is unchanged.

What is new in 1.21.3
- A "Check for updates" button on the This PC card, next to the version. It asks
  GitHub for the newest release now, instead of waiting for the automatic check,
  and it always ends in words: up to date (and which version GitHub has), a newer
  version is available (with both numbers), or the check did not finish and why.
- While it waits, the button says it is checking and the line under it counts the
  seconds, so a slow GitHub answer cannot look like another dead button.
- The press writes a line in PCCare.log before it does anything, and the answer
  stays under the button afterwards.
- The card also says when the last check was and what GitHub had then, so the
  question can be answered without pressing anything.

What is new in 1.21.2
- The Install button could look pressable and do nothing. It was disabled
  whenever the program was busy, but it kept its blue colour and its
  "Install selected (1)" text, so a press did nothing and said nothing. Now only
  "nothing is ticked" disables it: a press during a busy moment answers with a
  sentence, and every press writes a line in PCCare.log before it does anything.
- Every way the install can end now has words on the screen: still busy, the
  script missing, nothing ticked, Windows refused the permission, the background
  step could not start (with the reason), or the install is running. A press can
  no longer end in silence.
- Asking Windows for permission no longer combines two options Windows refuses
  together, and the process id of the background step is written to the log.
- If the background step has written nothing after 20 seconds, the status line
  says it is waiting, instead of the window looking dead for half an hour.
- A second way in: right-click a device, "Install the ticked updates (N)".

What is new in 1.21.1
- One Arabic line fixed: the banner for two problems said "حاجتين تستاهلوا نظرة",
  where the verb did not agree with its subject. It says "حاجتين تستاهل نظرة".
  Nothing else changed.

What is new in 1.21.0
- The check remembers itself. After each health check a small file is kept
  beside the program, and the next check compares against it and says what
  changed, on the card it belongs to: battery health from 94% to 88% on the
  battery card, free space down 12 GB on the disks card, two new crashes since
  the last check on the freezes card, new media errors if the drive reports any,
  and real-time protection or encryption turning on or off on the This PC card.
  Only changes a person would care about: a single point of battery health or a
  gigabyte or two of disk space is noise and is not mentioned. On the first run
  there is no last check, so nothing is said at all.
- The This PC card counts the programs that start with the machine, from the
  three Run keys and both startup folders. It is a view, not a switch: the card
  says so, and its button opens Task Manager, which is where they are turned
  off. Nothing is disabled from inside this program. If the list cannot be read,
  the card says the number is unknown, never zero.

What is new in 1.20.0
- The Arabic window is mirrored, not only translated: the layout turns round
  with the language, so the logo, the tabs and the buttons sit on the right and
  the eye starts where it should. Until now only the words were Arabic.
- One line above the cards says the state of the machine: how many devices,
  how many need attention, how many updates are waiting.
- The status line in the footer is cleared when you change tab, so nothing from
  the last screen sits on this one. The Report tab says when the last report was
  made, or that none has been made yet.
- One solid blue button per screen: on the Report tab the scan button is plain,
  so Make a new report is the only primary there.
- The device status words are ours, so they are Arabic in the Arabic build:
  سليم, محتاج تدخل, متوقف, and the reason carries the code. Device names and the
  Windows Update titles stay exactly as Windows gives them, because translating
  them would make them impossible to find again.
- A problem code now reads in words, not as CM_PROB_DISABLED: "It is turned off
  (code 22)".
- Two sentences that were still English are Arabic now: the updates summary and
  the failed-search line, and the right-click menu items.
- The sizes read 84 MB in Arabic, not MB 84.

What is new in 1.19.2
- The device list lost its "Class" column. SCSIAdapter and MEDIA tell a person
  nothing he can act on; the row keeps the device name, what is wrong in words,
  the driver, the date and the maker.
- In Arabic the tables now read right to left, headers and values the same way
  round, instead of a header on one side of a column and its value on the other.
- The footer starts empty instead of saying "Starting..." over a screen that is
  already full. The first real status line replaces it as soon as one exists.
- "Fix all safe" is now "Fix the safe ones", which says what the button does.
- The device list fills its card, so there is no band of empty card under it.

What is new in 1.19.1
- Three fixes found by drawing the window from the code before anyone opened it.
  The Report tab's folder button said "Folder" because its text collided with an
  older string of the same name; it says "Open the folder" now. The devices card
  was taller than the things inside it, which left an empty band under the list.
  And in Arabic the two footer lines sat on the left; they now sit on the right.

What is new in 1.19.0
- One window. A header with the name and the version, a row of tabs (Devices,
  Health, Maintenance, Report) and a footer that says what the program is doing
  and holds the buttons. The health and maintenance screens open inside this
  window instead of as separate windows.
- If a screen cannot be drawn, its tab says so and offers to open that screen in
  its own window or to draw it again. A screen failing never takes the window
  down with it.
- Windows Update is judged by what Windows Update recorded: when its last check
  finished with nothing wrong, and how many attempts failed in the last 14 days.
  It is never judged by whether its services are running, because on Windows 10
  and 11 those services are set to start on demand and sit stopped on a healthy
  machine. A stopped update service is a fact, not a fault, and the report says
  so in the same line.
- A device row that is flagged now says why on the row itself: the problem code
  Windows reports, or "Update available".
- The install button says how many it is about to install, for example
  "Install selected (3)", so there is no doubt about what a press will do.
- Free space stays on the Disks card next to the capacity, with the same warning
  below 10 percent and the same "Free up space" button.
- Power-on hours are only described in years above a full year of use. Below
  that the card gives months instead, so 1820 hours reads as about 3 months, not
  as three years.
- Every stop is one row in the Details of the freezes card: when it happened,
  what happened, and then the log line and the power at that moment when those
  are known.
- The report opens with a line saying what it contains: what Windows reports
  about this PC, no files, no passwords, no personal documents. Print it or save
  it as PDF from your browser.

What is new in 1.18.2
- The three cards that name a problem now carry the button that deals with it,
  on the card itself. Low free space gives "Free up space", which opens the
  maintenance window with the temporary folders already ticked; nothing is
  deleted until you press the button in that window. Encryption off gives
  "Open encryption setup", which opens the Windows page and stops there:
  turning encryption on is your decision, because it locks the disk behind a
  key you have to keep. The maintenance card, when it has no data yet, gives
  "Run the check", which runs the same scan the maintenance window runs.
- Shutdowns and service timeouts get no button, because there is nothing this
  program could do about them and a button that does nothing would be a lie.
- The This PC card now shows which version is running, so a screenshot answers
  the question. The report carries the same line.

What is new in 1.18.1
- The program is called PC Care now. The window, the report, the readmes, the
  exe and the launcher all carry the new name; nothing on screen says the old one.
- The drive numbers were wrong. Power-on hours, unsafe shutdowns and media
  errors were being read at the wrong place in the drive's health block, so a
  used drive reported zeros. The offsets are fixed, an empty block is reported
  as unknown instead of zero, and the raw bytes go to the log so the next run
  can be checked against them.
- The Details under each card are grouped by where the facts came from, with the
  value on the right, and the values a drive does not report are collected in one
  line instead of repeated between the numbers. The technical strings moved off
  the screen into the log, and there is a Copy the technical details button.
- Three new facts: free space on the disk, how long Windows has really been
  running (and whether Fast Startup makes a shutdown not a restart), and whether
  real-time protection and disk encryption are on.
- The footer now says what the program does: reading only, nothing is changed
  unless you press something. The maintenance tools are still there.
- The tool updates itself: it downloads the new release, checks it against the
  release checksums.txt, and only then applies it.
- The system errors card says what happened instead of which component wrote it
down: "A Windows service did not start: 30 times, last ..." instead of a
provider name and an event id. Those move to the technical record behind the
copy button and into the log.

What is new in 1.17
- The tool now asks for administrator rights once, at start-up, before it reads
  anything. Windows shows its usual prompt; the window you get afterwards is the
  run. If you say no, the tool carries on without the rights and every section
  that needs them says so in plain words. Nothing errors and nothing turns red.
- The drive's own numbers are read directly, which is what the health card was
  missing. Two reads sit behind it, in this order: the Windows storage counters
  (Get-StorageReliabilityCounter), then the drive's own health structures through
  DeviceIoControl, which is the NVMe health information log page 0x02 on an NVMe
  drive and the ATA SMART data on a SATA drive. No vendor tool and nothing
  downloaded: it is Windows' own storage interface plus the published structures.
- Every number now says which read produced it, under Details. The Windows
  counters and the drive's own log are kept apart from WMI and CIM, which carry
  no drive health data at all.
- A number neither read produced stays unknown, and the card says so. It no
  longer claims anything about what Windows does or does not provide.
- The tool records what the same read gives without administrator rights before
  it asks for them, and shows both attempts under Details. That is what makes the
  difference visible instead of argued about.

What is new in 1.16
- The disks card no longer claims Windows does not report power-on hours and
  error counts. It says what actually happened: the drive did not answer when the
  tool asked the storage subsystem, the direct read is not in this version, and
  the values stay unknown rather than guessed.

What is new in 1.15
- The evidence in the health window is open from the start, so nothing has to be
  clicked to be read. The link still closes it if you want the short view.
- The system errors card no longer turns red for a shutdown. It uses the same
  provider plus id rule as the freeze card, so a record that belongs on the
  freezes card cannot also colour this one, and DCOM and service noise stays a
  warning rather than an alarm.
- The cards fit the window: the vertical scrollbar's width is reserved before the
  card width is worked out, so there is no horizontal scrollbar at the bottom.

What is new in 1.14
- The freeze card can now say what the power was when the PC went off. The
  battery report keeps a recent-usage list with a timestamp, whether the machine
  was on the charger, and the charge left; the tool reads the last entry at or
  before the stop and says "it was on the battery at 4%" or "it was on the
  charger". When the report does not cover that moment, or the battery report is
  missing, the card keeps the three possibilities instead of guessing.

What is new in 1.13
- The health window follows the display scaling. Every size in it is worked out
  from the display's DPI instead of being a fixed pixel count, so at 125% or 150%
  the boxes grow with the text instead of clipping it. At 100% nothing changes:
  the scale is 1 and every number stays exactly as it was.

What is new in 1.12
- The health window draws the cards again. The card builder was returning the
  panel plus a list of internal indexes, so the window could not add it and
  quietly fell back to the plain list every time. That is fixed, and a test now
  fails if the same kind of leak comes back.
- If the cards ever cannot be drawn, the window says so in one line, points at
  PCCare.log, and shows the plain list underneath. The log entry carries the
  exception type, the message, the script line and the PowerShell and .NET
  versions, so the next failure names itself instead of hiding.

What is new in 1.11
- The health check is now a designed window instead of a wall of text. One line
  at the top says whether anything needs you, then one card for each part:
  disks, battery, memory, freezes, system errors and maintenance. Each card
  carries the big numbers with their units, a meter where a percentage means
  something, one plain sentence, and the evidence folded under "Details".
- A value Windows did not report is never shown as a number and never as a
  failure. It is left out, and the card says in words what is missing. Only a
  real problem turns a card red.
- The disk card now says plainly that Windows reports no power-on hours and no
  read or write error counts for this drive, and that reading those straight
  from the drive is not in this version. That is the next build.
- The report draws the same cards with the same words, so the window and the
  file say the same thing.
- The Windows Update repair section is now titled in Arabic in the Arabic
  report, like every other heading there.
- Freeze records are matched by the part of Windows that wrote the event and
  its number, never by the number alone. The same number is written by
  unrelated parts of Windows, so matching on it alone invented hardware faults
  out of failed updates and Hyper-V noise. Only these count now: disk 7, 11, 51
  and 153; storahci, stornvme and nvme 129; WHEA-Logger 17, 18 and 19; Display
  4101; Kernel-Power 41; EventLog 6008; WER-SystemErrorReporting 1001;
  Application Hang 1002. The stop code is read only from WER 1001 and
  Kernel-Power 41.
- The freeze card now says in words when the PC went off on its own, and the
  evidence sits on its own line, so a Latin event list never breaks an Arabic
  sentence.

What is new in 1.10
- Windows Update repair, the third part of the maintenance window. It stops the
  update services, moves SoftwareDistribution and the catroot2 database aside
  with a date in the name, and starts the services that were running again. It
  shows the service states before and after, and every folder it moved.
- "Put them back" reverses it: the saved folders are restored, and anything that
  took their place is moved aside first, so the undo is reversible too.
- Nothing is deleted, and no registry key is touched: the component
  re-registration that some guides do is left out on purpose, and the window
  says so.

What is new in 1.9
- Maintenance window, a new button in the footer, with two things in it.
  - System files: checks and repairs the Windows image and the system files in
    the order that works - the image first (DISM RestoreHealth), then the system
    files (SFC scannow) - and explains the exit code of each step in plain
    words, because the same number means different things for DISM, SFC and
    chkdsk. A tick box adds a disk scan first, off by default because it takes
    several more minutes. It needs administrator rights and says so.
  - Temporary files: shows what is there, with the size of each place, before
    anything is deleted. Only a fixed list of places is ever touched, links are
    never followed out of a folder, files in use are skipped and counted, and
    the delete only runs for the places you tick and confirm.
- The report gained a Maintenance section: each step with its command, exit
  code, plain meaning and result, and what the cleanup removed.
- Arabic text now isolates every Latin or numeric token inside it (Unicode
  LRI/PDI), so a stop code never splits across a line and a bracket stays on
  the side it belongs to. Arabic tables in the report read right to left, with
  technical cells kept left to right.

What is new in 1.8
- Freezes and crashes: a new section that reads what Windows itself recorded
  and says why the PC stopped. It looks at display driver timeouts (4101),
  bugchecks (1001), unexpected shutdowns (41 and 6008), application hangs
  (1002), disk resets and timeouts (7, 11, 51, 129, 153) and hardware errors
  (17, 18, 19) over the last 14 days, groups the records that belong to the
  same moment, and gives each stop a plain reason: a graphics driver that hung,
  a crash with a named stop code, a disk that stopped answering, a hardware
  error, an application that stopped responding, or a stop with no crash dump.
  When the records do not point at a cause, it says exactly that instead of
  guessing.
- Every value now carries its status and its source: available, not supported,
  unavailable, permission required, or error. A value Windows did not report is
  never shown as a number, and each section names where its numbers came from.
- "Run as administrator" in the health window, for the values that need it.
  Without it those values show "permission required" and the reason.

What is new in 1.7
- Health check: a new button that reads the disks (Windows storage reliability
  counters), the battery (design capacity against full charge capacity), the
  memory modules, and the System log for the last seven days. Everything is
  read-only: nothing is changed, deleted or installed.
- Language: English is the default everywhere. Arabic is a choice in Settings.
  Both are complete: the window, the dialogs, the fix panel, the report and the
  backup note follow the setting, and one language never shows text from the
  other. The log file stays English on purpose, because it is a technical file.
- Settings are saved next to the program (PCCare.settings.json), so a copy
  on a USB stick keeps its own language.

One window at a time: if you open it while it is already open, it does not open
a second copy. It brings the running window to the front and tells you.

No automatic scan: it opens, reads the devices locally (about a second), and
asks Windows Update only when you press Start scan. Stop really stops the
search, because it closes the search process itself.

The five things it does
1. Lists every device with its current driver: name, class, status, version,
   date, provider.
2. Asks Windows Update for a newer driver and shows what is available, its
   version, size and the device it belongs to.
3. Back up drivers: copies the drivers that are installed now into a folder
   called "Driver Backups" on the Desktop, with a how-to-restore.txt inside.
   Windows does the copying (Export-WindowsDriver, or pnputil when that is not
   available). Nothing is downloaded. It also tries to make a restore point.
4. Health check: disks, battery, memory, system errors, and the freezes and
   crashes Windows recorded, with one plain line per finding saying what it
   means.
5. Maintenance: system file repair with the exit codes explained, a temporary
   file cleanup that shows what it will remove first, and a Windows Update
   repair that moves the update folders aside and can put them back.
5. Writes an HTML report: every device, what is available, install results, the
   backup, the health check, the log path, and the vendor link for each device.
   The exact model, service tag and main board are at the top so you can find
   the right driver on the vendor page.

Before any install the tool takes the backup first. If the backup fails it
installs nothing, and asks you: try without a backup or not. The default is no.
Nothing is installed without your choice.

Fixing a device with a problem
Right-click a device (or double-click) and choose "Fix this device". The panel
shows the code Windows reports and what it means, the kind of problem (missing
driver, will not start, switched off, needs a restart, resource conflict,
driver refused, hardware not seen), the evidence the tool found, and the step it
would take. "Skip this step" moves on.

The only steps allowed: restart the device, turn it on, look for hardware
changes, install the Windows Update driver (through the same path that takes the
backup), and use a newer driver already on the PC.

After each step it reads the device again and shows the code before and after.
If it is fixed it stops. If not, it tries the next step once and then says there
is no safe step left and gives you the vendor page.

"Fix all safe" runs one step on each device with a problem, with one
confirmation. Display, network, storage, keyboard and mouse devices are left out
of the bulk action, and get an extra confirmation when you do them yourself.

What it never does: it does not delete a driver, does not edit the registry,
does not restart the PC, and does not bypass a signature warning.

Putting an old driver back
1. Device Manager, right-click the device, Properties, Driver tab, Roll back
   driver. This works while Windows still keeps the previous driver, which is
   usually right after an update.
2. If that button is greyed out: Update driver, Browse my computer, pick the
   backup folder, tick Include subfolders, Next.
3. If the PC itself misbehaves: System Restore, choose the point named
   "PC Care".
4. If the screen or the network stops working: hold Shift while clicking
   Restart to get into Safe Mode, then do step 1 or 2 there.

Reading the health check
- Disks: Windows reports health, temperature, wear, read and write errors and
  power-on hours for each physical disk. Wear and error counters are what
  Windows exposes, not the full SMART table, and a disk can still fail while
  its counters look fine. The verdict line is a warning, not a guarantee.
- Battery: design capacity against full charge capacity is the health
  percentage, plus the cycle count and the current charge.
- Memory: the modules Windows reports, their slots and speed. Reading the
  modules is not a test. If Windows reports crashes, a memory test needs a
  restart: Start, type Windows Memory Diagnostic, let it run.
- System errors: critical and error events from the System log for the last
  seven days, grouped by source and event ID, with a plain line for the ones
  that matter (unexpected shutdown, disk errors, hardware errors, crashes).

Report and privacy
"Open report" writes an HTML report with everything above. It contains the
service tag of your PC, so take care who you send it to. The .txt next to it is
the plain technical version, in English, like the log.

The log
PCCare.log sits next to the tool and records each run step by step: the
time, the steps, warnings, errors and the result of every install or backup.
"View log" opens it. When it passes half a megabyte it rotates to
PCCare.1.log, so only two files are kept. It does not record tokens or
passwords (the tool uses none), user name, machine name, serial number or the
content of any file.

Building the exe
Double-click "Build exe.cmd" once. It downloads the ps2exe build tool from the
official PowerShell Gallery (powershellgallery.com), installs it for the current
user only, without admin, and produces PCCare.exe next to the files. The
build takes the real version number (1.17.0.0) and the icon from PCCare.ico.
The ps2exe module stays installed for this user. To remove it:
  Uninstall-Module ps2exe

What it does not cover
- BIOS and firmware: done from the maker page (link in the report).
- Graphics and chipset drivers: from NVIDIA / AMD / Intel directly, not from
  Windows Update (link in the report).
- Anything Windows Update has not published for this device.
- It does not put an old driver back by itself. It copies the current ones and
  tells you the steps.
- It does not restart the PC. It tells you when a restart is needed.
- Install and backup need admin rights, so Windows asks for permission.
- The backup takes disk space on the Desktop (hundreds of megabytes). You can
  delete old folders at any time.

No file is downloaded from any other site, and nothing is installed without
your choice.
