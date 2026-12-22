Driver Tool 1.9

A small window that lists every device on this PC with its current driver, asks
Windows Update for driver updates, installs only the ones you pick, checks the
health of the disks, the battery and the memory, and writes a full report.

Run it: double-click "Driver Tool.cmd", or DriverTool.exe once you build it.
No console is left open, and nothing is installed on the PC.

The exe stands alone. The whole script is inside it, so DriverTool.ps1 does not
need to sit next to it. The .cmd and the .ps1 are still there if you prefer to
run without building.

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
- Settings are saved next to the program (DriverTool.settings.json), so a copy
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
5. Maintenance: system file repair with the exit codes explained, and a
   temporary file cleanup that shows what it will remove first.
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
   "Driver Tool".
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
DriverTool.log sits next to the tool and records each run step by step: the
time, the steps, warnings, errors and the result of every install or backup.
"View log" opens it. When it passes half a megabyte it rotates to
DriverTool.1.log, so only two files are kept. It does not record tokens or
passwords (the tool uses none), user name, machine name, serial number or the
content of any file.

Building the exe
Double-click "Build exe.cmd" once. It downloads the ps2exe build tool from the
official PowerShell Gallery (powershellgallery.com), installs it for the current
user only, without admin, and produces DriverTool.exe next to the files. The
build takes the real version number (1.9.0.0) and the icon from DriverTool.ico.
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
