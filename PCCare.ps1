<#
  PC Care 1.21.22
  A small window that lists every device on this PC with its current driver,
  asks Windows Update for available driver updates, and installs only the ones
  you pick. It also checks the health of the disks, the battery, the memory and
  the System log, writes an HTML report, and gives the official vendor pages
  for hardware whose real driver does not come from Windows Update.

  Two languages: English by default, Arabic from Settings. Every visible string
  comes from one table, so the two never mix. The log stays English.

  Modes:
    -Mode Gui     (default) the window
    -Mode Worker  background scan / backup / install / health, writes a JSON result file

  Windows 10 / 11, Windows PowerShell 5.1. No external modules, no installers.
#>

[CmdletBinding()]
param(
    [ValidateSet('','Gui','Worker','Launch','Build','Render')]
    [string]$Mode = '',

    [ValidateSet('','Search','Install','Backup','DeviceFix','UpdateCheck','Health','CleanupScan','CleanupRun','Repair','WuRepair')]
    [string]$WorkerTask = '',

    [string]$OutFile = '',
    [string]$PickFile = '',

    # UpdateCheck worker only: ask GitHub what the newest version is and stop.
    # A check that runs by itself never downloads the release.
    [switch]$CheckOnly,

    # Set only on the copy this program starts when it asks Windows for
    # administrator rights. A copy carrying it never asks again, so a wrong
    # elevation test on a machine can never turn into a loop of windows.
    [switch]$Relaunched,

    # Render mode only: where the pictures go, and which language to draw.
    # It is here so a machine with nobody in front of it can draw the real
    # window and send the pictures back.
    [string]$RenderOut = '',
    [ValidateSet('','en','ar')]
    [string]$Lang = '',

    # Render mode only: also ask Windows Update for updates before drawing the
    # devices tab. Off by default, because it needs the network and is slow.
    [switch]$RenderScan,

    # Render mode only: draw the screen the way it looks when Windows answers
    # the device query with nothing at all. The real query is skipped, so the
    # empty state can be photographed on a machine that has devices.
    [switch]$RenderEmptyDevices,

    # Render mode only: draw four labelled sample devices, one of each kind, so
    # the headline can be photographed with every clause in it. Nothing here
    # claims to be this machine.
    [switch]$RenderSampleDevices,

    # Render mode only: change the language from the running window before the
    # pictures are taken. Some text is only ever rewritten by that path, so a
    # window built in a language can look right while a switched one does not.
    [ValidateSet('','en','ar')]
    [string]$RenderSwitchTo = '',

    # Render mode only: draw the disk wear as this percentage instead of the
    # real one. The runner's disk reports 0%, so the amber and red branches of
    # the wear bar never run there and their colour cannot be photographed.
    [int]$RenderWear = -1,

    # Render mode only: write one made-up install record so the undo button can
    # be photographed in the state a real user would see it. The record and the
    # backup folder it points at are created here and say so in the log.
    [switch]$RenderJournal,

    # Render mode only: fill the startup list and the battery estimate with
    # samples through the same drawing path, so their sentences can be
    # photographed on a machine that has neither. Logged as forced.
    [switch]$RenderSampleLists,

    # Render mode only: scroll the health stack by this many pixels before the
    # health picture, so a card below the fold can be photographed instead of
    # assumed. 0 leaves the top of the stack where it always was.
    [int]$RenderScroll = 0
)

# The window, the watchdog and the background workers are all this one program.
# When it runs as a compiled exe, the script is inside the exe, so a child
# process is the exe itself. Environment variables carry the mode, because a
# compiled exe and a .ps1 do not take arguments the same way.
if (-not $Mode) {
    if ($env:DRIVERTOOL_MODE) { $Mode = [string]$env:DRIVERTOOL_MODE } else { $Mode = 'Gui' }
}
if (-not $WorkerTask) {
    if ($env:DRIVERTOOL_TASK) { $WorkerTask = [string]$env:DRIVERTOOL_TASK } else { $WorkerTask = 'Search' }
}
if (-not $OutFile -and $env:DRIVERTOOL_OUT) { $OutFile = [string]$env:DRIVERTOOL_OUT }
if (-not $PickFile -and $env:DRIVERTOOL_PICK) { $PickFile = [string]$env:DRIVERTOOL_PICK }
if (-not $RenderOut -and $env:DRIVERTOOL_RENDER_OUT) { $RenderOut = [string]$env:DRIVERTOOL_RENDER_OUT }
if (-not $Lang -and $env:DRIVERTOOL_LANG) { $Lang = [string]$env:DRIVERTOOL_LANG }

# Render mode draws the real window on a machine with nobody in front of it.
# It never asks for rights, never opens a dialog and never sends anything.
$script:RenderMode = ($Mode -eq 'Render')
$script:RenderSwitchTo = [string]$RenderSwitchTo
$script:RenderWear = [int]$RenderWear
$script:RenderJournal = [bool]$RenderJournal
$script:RenderSampleLists = [bool]$RenderSampleLists
$script:RenderScroll = [int]$RenderScroll
$script:RenderOut = [string]$RenderOut
$script:ForceLang = [string]$Lang
$script:RenderScan = [bool]$RenderScan
$script:RenderEmptyDevices = [bool]$RenderEmptyDevices
$script:RenderSampleDevices = [bool]$RenderSampleDevices

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'

$ScriptVersion = '1.21.22'
$StartedAt     = Get-Date
$Stamp         = $StartedAt.ToString('yyyy-MM-dd_HH-mm-ss')

$script:LogLines = New-Object System.Collections.ArrayList
$script:Warnings = New-Object System.Collections.ArrayList
$script:LogPath = ''
$script:LogRole = 'gui'
# =====================================================================
# Language. English is the default; Arabic is a choice in Settings.
# Every visible string comes from this table, so one language never
# leaks into the other. The log stays English on purpose: it is a
# technical file, not part of the interface.
# =====================================================================

$script:Lang = 'en'
$script:Str = @{

    'app.subtitle'            = @{ en = 'Devices, drivers and fixes for this PC'; ar = 'الأجهزة والدرايفرات وإصلاحها على الكمبيوتر ده' }
    'app.version'             = @{ en = 'version {0}'; ar = 'نسخة {0}' }
    'app.machine'             = @{ en = ''; ar = '' }

    'btn.scan'                = @{ en = 'Start scan'; ar = 'ابدأ الفحص' }
    'btn.stop'                = @{ en = 'Stop'; ar = 'وقف' }
    'btn.install'             = @{ en = 'Install selected'; ar = 'ثبّت المختار' }
    'btn.selectAll'           = @{ en = 'Select all'; ar = 'اختار الكل' }
    'btn.clearAll'            = @{ en = 'Clear all'; ar = 'شيل الاختيار' }
    'btn.backup'              = @{ en = 'Back up drivers'; ar = 'نسخة احتياطية للدرايفرات' }
    'btn.fixAll'              = @{ en = 'Fix the safe ones'; ar = 'صلّح اللي آمن' }
    'btn.log'                 = @{ en = 'View log'; ar = 'اللوج' }
    'btn.report'              = @{ en = 'Open report'; ar = 'التقرير' }
    'btn.close'               = @{ en = 'Close'; ar = 'إغلاق' }
    'btn.download'            = @{ en = 'Download update'; ar = 'نزّل التحديث' }
    'btn.settings'            = @{ en = 'Settings'; ar = 'الإعدادات' }
    'btn.openFolder'          = @{ en = 'Open the folder'; ar = 'افتح الفولدر' }
    'btn.yes'                 = @{ en = 'Yes'; ar = 'أيوه' }
    'btn.no'                  = @{ en = 'No'; ar = 'لأ' }
    'btn.ok'                  = @{ en = 'OK'; ar = 'تمام' }

    'grp.updates'             = @{ en = '  Driver updates available from Windows Update'; ar = '  تحديثات الدرايفرات المتاحة من Windows Update' }
    'grp.devices'             = @{ en = '  Devices on this computer'; ar = '  الأجهزة على الكمبيوتر ده' }
    'grp.diag'                = @{ en = '  Health check'; ar = '  فحص الصحة' }

    'col.update'              = @{ en = 'Update'; ar = 'التحديث' }
    'col.version'             = @{ en = 'Version'; ar = 'الإصدار' }
    'col.size'                = @{ en = 'Size'; ar = 'الحجم' }
    'col.deviceOnPc'          = @{ en = 'Device on this PC'; ar = 'الجهاز على الكمبيوتر' }
    'col.device'              = @{ en = 'Device'; ar = 'الجهاز' }
    'col.class'               = @{ en = 'Class'; ar = 'النوع' }
    'col.tick'                = @{ en = 'Tick'; ar = 'علّم' }
    'col.status'              = @{ en = 'Status'; ar = 'الحالة' }
    'col.drvVersion'          = @{ en = 'Driver version'; ar = 'إصدار الدرايفر' }
    'col.date'                = @{ en = 'Date'; ar = 'التاريخ' }
    'col.provider'            = @{ en = 'Provider'; ar = 'الشركة' }

    'filter.all'              = @{ en = 'All devices'; ar = 'كل الأجهزة' }
    'filter.updates'          = @{ en = 'Only devices with an update'; ar = 'الأجهزة اللي ليها تحديث بس' }
    'filter.problems'         = @{ en = 'Only devices with a problem'; ar = 'الأجهزة اللي فيها مشكلة بس' }

    'hint.rightClick'         = @{ en = 'Right-click a device for more'; ar = 'بالزر الأيمن على الجهاز لمزيد' }
    'hint.nothingInstalled'   = @{ en = 'Nothing is installed until you tick an update, press Install, and confirm.'; ar = 'مفيش أي حاجة بتتثبت غير لما تعلّم على تحديث وتدوس تثبيت وتوافق.' }

    'status.starting'         = @{ en = 'Starting...'; ar = 'بيبدأ...' }
    'status.readingDevices'   = @{ en = 'Reading devices...'; ar = 'بيقرا الأجهزة...' }
    'status.devicesFound'     = @{ en = 'Devices found: {0}. Press Start scan when you want the Windows Update check.'; ar = 'أجهزة اتقريت: {0}. دوس ابدأ الفحص لما تحب يسأل Windows Update.' }
    'status.notScanned'       = @{ en = 'Not scanned yet. Press Start scan to ask Windows Update.'; ar = 'لسه مفيش فحص. دوس ابدأ الفحص عشان يسأل Windows Update.' }
    'status.scanning'         = @{ en = 'Asking Windows Update for driver updates. This can take up to two minutes.'; ar = 'بيسأل Windows Update عن تحديثات الدرايفرات. ممكن ياخد لحد دقيقتين.' }
    'status.scanStopped'      = @{ en = 'Stopped. The Windows Update search was cancelled, nothing was changed.'; ar = 'اتوقف. البحث في Windows Update اتلغى، ومفيش أي حاجة اتغيرت.' }
    'status.stopped'          = @{ en = 'Stopped. Nothing was changed.'; ar = 'اتوقف. مفيش أي حاجة اتغيرت.' }
    'status.updatesAvailable' = @{ en = 'Driver updates available: {0}. Nothing is installed until you tick one and press Install.'; ar = 'تحديثات درايفر متاحة: {0}. مفيش أي حاجة بتتثبت غير لما تعلّم وتدوس تثبيت.' }
    'status.noUpdates'        = @{ en = 'Windows Update has no newer driver for this PC right now.'; ar = 'Windows Update ماعندهوش درايفر أحدث للكمبيوتر ده دلوقتي.' }
    'status.noUpdatesLong'    = @{ en = 'No driver updates from Windows Update. Graphics, chipset and BIOS drivers come from the vendor - open the report for the links.'; ar = 'مفيش تحديثات من Windows Update. درايفرات كارت الشاشة والـchipset والـBIOS بتيجي من الشركة - افتح التقرير للينكات.' }
    'status.wuFailed'         = @{ en = 'Windows Update could not be searched.'; ar = 'مش قادر يسأل Windows Update.' }
    'status.wuFailedSummary'  = @{ en = 'Windows Update search failed.'; ar = 'البحث في Windows Update فشل.' }
    'status.installing'       = @{ en = 'Copying the current drivers to a backup folder first, then installing them ({0}). This can take a few minutes.'; ar = 'بينسخ الدرايفرات الحالية في فولدر نسخة احتياطية الأول، وبعدها يثبّت التحديثات دي ({0}). ممكن ياخد كام دقيقة.' }
    'status.installingNoBk'   = @{ en = 'Installing without a backup, as you chose.'; ar = 'بيثبّت من غير نسخة احتياطية، زي ما اخترت.' }
    'status.installNotStart'  = @{ en = 'The install did not start.'; ar = 'التثبيت مابدأش.' }
    'status.backupWorking'    = @{ en = 'Copying the drivers that are on this PC now. Windows may ask for permission.'; ar = 'بينسخ الدرايفرات اللي على الكمبيوتر دلوقتي. ويندوز ممكن يطلب صلاحية.' }
    'status.backupNotStart'   = @{ en = 'The backup did not start.'; ar = 'النسخة الاحتياطية مابدأتش.' }
    'status.backupDone'       = @{ en = 'Driver backup: {0}'; ar = 'نسخة احتياطية للدرايفرات: {0}' }
    'status.backupFailed'     = @{ en = 'The driver backup did not work.'; ar = 'النسخة الاحتياطية ماعملتش.' }
    'status.bulkWorking'      = @{ en = 'Trying one safe step on each device in this list ({0}). Windows may ask for permission.'; ar = 'بيجرّب خطوة آمنة واحدة على كل جهاز في القايمة دي ({0}). ويندوز ممكن يطلب صلاحية.' }
    'status.bulkDone'         = @{ en = 'Done with the bulk step. Check the device list for what changed.'; ar = 'خلصت خطوة الإصلاح الجماعي. بص على قايمة الأجهزة عشان تشوف إيه اللي اتغير.' }
    'status.report'           = @{ en = 'Report: {0}'; ar = 'التقرير: {0}' }
    'status.timeoutTask'      = @{ en = 'The task took too long and was stopped. Check the internet connection and press Start scan again.'; ar = 'المهمة خدت وقت أطول من اللازم فاتوقفت. اتأكد من النت ودوس ابدأ الفحص تاني.' }
    'status.timeoutBackup'    = @{ en = 'The backup took too long and was stopped. Nothing was installed.'; ar = 'النسخة الاحتياطية خدت وقت أطول من اللازم فاتوقفت. مفيش أي حاجة اتثبتت.' }
    'status.timeoutInstall'   = @{ en = 'The install took too long to answer. Open the report to see how far it got.'; ar = 'التثبيت خد وقت أطول من اللازم. افتح التقرير عشان تشوف وصل لفين.' }
    'status.updateFound'      = @{ en = 'Version {0} is on GitHub. The download is checked against the release checksums.txt.'; ar = 'نسخة {0} موجودة على GitHub. الملف بيتأكد من checksums.txt بتاع نفس الريلز.' }
    'status.updateDownloading'= @{ en = 'Downloading the update...'; ar = 'بينزّل التحديث...' }
    'status.updateVerified'   = @{ en = 'Update downloaded and verified: {0}'; ar = 'التحديث اتنزّل واتأكد: {0}' }
    'status.updateNoSums'     = @{ en = 'Update not verified, file deleted.'; ar = 'التحديث ماتأكدش، والملف اتمسح.' }
    'status.updateBadSum'     = @{ en = 'Update failed the checksum, file deleted.'; ar = 'التحديث ماطابقش الـchecksum، والملف اتمسح.' }
    'status.problemReading'   = @{ en = 'Problem while reading the result: {0}'; ar = 'مشكلة وأنا بقرا النتيجة: {0}' }
    'status.resultUnreadable' = @{ en = 'The result could not be read.'; ar = 'النتيجة مقدرتش تتقري.' }
    'status.scriptMissing'    = @{ en = 'PCCare.ps1 is missing next to the program. Keep PCCare.ps1 in the same folder as PCCare.exe.'; ar = 'PCCare.ps1 مش موجود جنب البرنامج. سيبه في نفس الفولدر بتاع PCCare.exe.' }

    'dlg.confirmInstall.title'= @{ en = 'Confirm install'; ar = 'تأكيد التثبيت' }
    'dlg.confirmInstall.body' = @{ en = 'Install these driver updates ({0})?' + "`r`n`r`n" + '{1}' + "`r`n" + 'First the tool copies the drivers that are on this PC now to a folder on the Desktop (Driver Backups). If that copy fails, nothing is installed.' + "`r`n`r`n" + 'Windows may ask to restart afterwards. Nothing else on the PC is touched.'; ar = 'أثبّت تحديثات الدرايفر دي ({0})؟' + "`r`n`r`n" + '{1}' + "`r`n" + 'الأداة هتنسخ درايفرات الكمبيوتر الحالية في فولدر Driver Backups على الديسكتوب الأول. لو النسخ فشل، مش هيثبّت حاجة.' + "`r`n`r`n" + 'ويندوز ممكن يطلب ريستارت بعدها. مفيش أي حاجة تانية على الكمبيوتر هتتلمس.' }
    'dlg.pickFirst'           = @{ en = 'Tick at least one update first.'; ar = 'علّم على تحديث واحد على الأقل الأول.' }
    'dlg.done.title'          = @{ en = 'Done'; ar = 'خلص' }
    'dlg.done.installed'      = @{ en = 'Installed {0} of {1}.'; ar = 'اتثبت {0} من {1}.' }
    'dlg.done.failed'         = @{ en = '{0} did not install.'; ar = '{0} ماتثبتوش.' }
    'dlg.done.changed'        = @{ en = 'Devices changed: {0}.'; ar = 'أجهزة اتغيرت: {0}.' }
    'dlg.done.restart'        = @{ en = 'Restart the PC to finish.'; ar = 'اعمل ريستارت للكمبيوتر عشان يكمل.' }
    'dlg.done.report'         = @{ en = 'Full report: {0}'; ar = 'التقرير الكامل: {0}' }
    'dlg.done.backup'         = @{ en = 'Backup of the old drivers: {0}'; ar = 'نسخة الدرايفرات القديمة: {0}' }

    'dlg.backupDone.title'    = @{ en = 'Backup'; ar = 'النسخة الاحتياطية' }
    'dlg.backupDone.body'     = @{ en = 'Backup done.' + "`r`n`r`n" + 'Driver packages: {0}, {1}.' + "`r`n" + '{2}' + "`r`n`r`n" + 'Restore point: {3}' + "`r`n`r`n" + 'Open the folder?'; ar = 'النسخة الاحتياطية خلصت.' + "`r`n`r`n" + 'درايفرات: {0}، {1}.' + "`r`n" + '{2}' + "`r`n`r`n" + 'نقطة الاستعادة: {3}' + "`r`n`r`n" + 'أفتح الفولدر؟' }
    'dlg.backupFailed.title'  = @{ en = 'Backup'; ar = 'النسخة الاحتياطية' }
    'dlg.backupFailed.body'   = @{ en = 'The driver backup did not work.' + "`r`n`r`n" + '{0}'; ar = 'النسخة الاحتياطية ماعملتش.' + "`r`n`r`n" + '{0}' }
    'dlg.backupBlocked.title' = @{ en = 'Backup failed'; ar = 'النسخة الاحتياطية فشلت' }
    'dlg.backupBlocked.body'  = @{ en = 'Nothing was installed. The PC is exactly as it was.' + "`r`n`r`n" + 'The backup did not work: {0}' + "`r`n`r`n" + 'Install the selected updates anyway, without a backup?'; ar = 'مفيش أي حاجة اتثبتت. الكمبيوتر زي ما هو.' + "`r`n`r`n" + 'النسخة الاحتياطية ماعملتش: {0}' + "`r`n`r`n" + 'أثبّت التحديثات المختارة برضه، من غير نسخة احتياطية؟' }
    'dlg.nothingInstalled'    = @{ en = 'Nothing was installed: the driver backup did not work.'; ar = 'مفيش أي حاجة اتثبتت: النسخة الاحتياطية ماعملتش.' }
    'dlg.selectionLost'       = @{ en = 'The selection was lost. Tick the updates again and press Install selected.'; ar = 'الاختيار ضاع. علّم على التحديثات تاني ودوس ثبّت المختار.' }

    'dlg.update.title'        = @{ en = 'Update'; ar = 'التحديث' }
    'dlg.update.body'         = @{ en = 'Downloaded and checked against the release checksums.txt.' + "`r`n`r`n" + '{0}' + "`r`n`r`n" + 'Unzip it over the folder you run the tool from when you are ready. The tool does not replace itself.' + "`r`n`r`n" + 'Open the folder now?'; ar = 'اتنزّل واتأكد من checksums.txt بتاع الريلز.' + "`r`n`r`n" + '{0}' + "`r`n`r`n" + 'فك الضغط فوق الفولدر اللي بتشغل منه الأداة لما تكون جاهز. الأداة مش بتستبدل نفسها.' + "`r`n`r`n" + 'أفتح الفولدر دلوقتي؟' }
    'dlg.update.noSums.title' = @{ en = 'PC Care'; ar = 'أداة الدرايفر' }
    'dlg.update.noSums.body'  = @{ en = 'That release does not publish both the zip and checksums.txt, so nothing was downloaded.'; ar = 'الريلز ده مش ناشر الزيب وchecksums.txt مع بعض، فمفيش حاجة اتنزّلت.' }
    'dlg.update.badSums.title'= @{ en = 'PC Care'; ar = 'أداة الدرايفر' }
    'dlg.update.badSums.body' = @{ en = 'checksums.txt has no line for {0}, so the download was deleted and nothing is trusted.'; ar = 'checksums.txt مفيهوش سطر للملف {0}، فالملف اتمسح ومفيش حاجة اتعتمدت.' }
    'dlg.update.mismatch.title'= @{ en = 'PC Care'; ar = 'أداة الدرايفر' }
    'dlg.update.mismatch.body'= @{ en = 'The downloaded file does not match the checksum in the release, so it was deleted. Nothing was run.'; ar = 'الملف اللي اتنزّل مش مطابق للـchecksum اللي في الريلز، فاتمسح. مفيش أي حاجة اتشغلت.' }

    'dlg.settings.title'      = @{ en = 'Settings'; ar = 'الإعدادات' }
    'dlg.settings.language'   = @{ en = 'Language'; ar = 'اللغة' }
    'dlg.settings.languageNote' = @{ en = 'The window and the report follow this. The log stays in English.'; ar = 'النافذة والتقرير بيتبعوا الاختيار ده. اللوج بيفضل إنجليزي.' }
    'dlg.settings.saved'      = @{ en = 'Saved.'; ar = 'اتحفظ.' }
    'dlg.settings.save'       = @{ en = 'Save'; ar = 'حفظ' }
    'dlg.settings.cancel'     = @{ en = 'Cancel'; ar = 'إلغاء' }

    'err.couldNotOpen'        = @{ en = 'Could not open the report.'; ar = 'مقدرتش أفتح التقرير.' }
    'err.couldNotWriteReport' = @{ en = 'Could not write the report.'; ar = 'مقدرتش أكتب التقرير.' }
    'err.scanFailed'          = @{ en = 'Scan failed.'; ar = 'الفحص فشل.' }
    'err.installFailed'       = @{ en = 'Install failed.'; ar = 'التثبيت فشل.' }
    'err.stopFailed'          = @{ en = 'Could not stop the scan.'; ar = 'مقدرتش أوقف الفحص.' }
    'err.backupStart'         = @{ en = 'The backup could not start.'; ar = 'النسخة الاحتياطية مابدأتش.' }
    'err.bulkStart'           = @{ en = 'The bulk fix could not start.'; ar = 'الإصلاح الجماعي مابدأش.' }
    'err.openBrowser'         = @{ en = 'Could not open the browser.'; ar = 'مقدرتش أفتح المتصفح.' }
    'err.openVendorPage'      = @{ en = 'Could not open the vendor page.'; ar = 'مقدرتش أفتح صفحة الشركة.' }
    'err.fixPanel'            = @{ en = 'Could not open the fix panel.'; ar = 'مقدرتش أفتح لوحة الإصلاح.' }
    'err.fixStep'             = @{ en = 'The step failed.'; ar = 'الخطوة فشلت.' }
    'err.download'            = @{ en = 'The update could not be downloaded.'; ar = 'التحديث ماعرفش يتنزّل.' }
    'err.startup'             = @{ en = 'Startup failed.'; ar = 'البداية فشلت.' }
    'err.readDevices'         = @{ en = 'Could not read the devices on this PC.'; ar = 'مقدرتش أقرا أجهزة الكمبيوتر.' }
    'err.fatal'               = @{ en = 'PC Care stopped.'; ar = 'أداة الدرايفر وقفت.' }

    'already.title'           = @{ en = 'PC Care'; ar = 'أداة الدرايفر' }
    'already.body'            = @{ en = 'PC Care is already open.' + "`r`n`r`n" + 'That window has been brought to the front.'; ar = 'الأداة مفتوحة بالفعل.' + "`r`n`r`n" + 'جبتلك النافذة اللي شغالة قدامك.' }
    'already.bodyNoWindow'    = @{ en = 'PC Care is already open.' + "`r`n`r`n" + 'Look for it on the taskbar.'; ar = 'الأداة مفتوحة بالفعل.' + "`r`n`r`n" + 'بص عليها في التاسك بار.' }
}

$script:Settings = $null

function Get-DataDir {
    # Settings and the update cache live next to the program, so a copy on a USB
    # stick keeps its own settings. If that folder cannot be written, the user's
    # local app data folder is used instead.
    $self = ''
    try { $self = Get-SelfPath } catch { $self = '' }
    $base = ''
    if ($self) { try { $base = Split-Path -Parent $self } catch { $base = '' } }
    if ($base -and (Test-Path -LiteralPath $base)) {
        $probe = Join-Path $base ('.dt-write-' + [guid]::NewGuid().ToString('N') + '.tmp')
        try {
            [System.IO.File]::WriteAllText($probe, 'x')
            Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
            return $base
        } catch { }
    }
    $local = ''
    try { $local = [string]$env:LOCALAPPDATA } catch { $local = '' }
    if (-not $local) { try { $local = [Environment]::GetFolderPath('LocalApplicationData') } catch { $local = '' } }
    if (-not $local) { return (Get-OutDir) }
    $dir = Join-Path $local 'PCCare'
    try { if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null } } catch { }
    return $dir
}

function Get-SettingsPath { return (Join-Path (Get-DataDir) 'PCCare.settings.json') }

function Read-Settings {
    $h = @{}
    try {
        $p = Get-SettingsPath
        # the file was called DriverTool.settings.json before the rename: read
        # it once if the new one is not there, so a choice is not thrown away
        if (-not (Test-Path -LiteralPath $p)) {
            try {
                $old = Join-Path (Split-Path -Parent $p) 'DriverTool.settings.json'
                if (Test-Path -LiteralPath $old) { $p = $old }
            } catch { }
        }
        if (Test-Path -LiteralPath $p) {
            $raw = [System.IO.File]::ReadAllText($p)
            if ($raw -and $raw.Trim()) {
                $obj = $raw | ConvertFrom-Json
                foreach ($prop in $obj.PSObject.Properties) { $h[$prop.Name] = $prop.Value }
            }
        }
    } catch { }
    return $h
}

function Save-Settings {
    param($Hash)
    try {
        $p = Get-SettingsPath
        $obj = [ordered]@{}
        if ($null -ne $Hash) {
            foreach ($k in @($Hash.Keys)) { $obj[[string]$k] = $Hash[$k] }
        }
        $json = ($obj | ConvertTo-Json -Depth 4)
        [System.IO.File]::WriteAllText($p, $json, (New-Object System.Text.UTF8Encoding($false)))
        return $true
    } catch {
        try { Warn-Line ('could not save settings: ' + $_.Exception.Message) } catch { }
        return $false
    }
}

function Get-Setting {
    param([string]$Name, $Default)
    if ($null -eq $script:Settings) { return $Default }
    if ($script:Settings.ContainsKey($Name)) { return $script:Settings[$Name] }
    return $Default
}

function Set-Setting {
    param([string]$Name, $Value)
    if ($null -eq $script:Settings) { $script:Settings = @{} }
    $script:Settings[$Name] = $Value
    return (Save-Settings $script:Settings)
}

function Initialize-Language {
    # a render is asked for in one language, and reads no setting for it
    if ($script:ForceLang) { $script:Lang = [string]$script:ForceLang; return }
    if ($null -eq $script:Settings) { $script:Settings = Read-Settings }
    $l = [string](Get-Setting 'language' 'en')
    if ($l -eq 'ar') { $script:Lang = 'ar' } else { $script:Lang = 'en' }
}


# =====================================================================
# Arabic and Latin in one line. Every Latin or numeric token inside an
# Arabic sentence is marked with a left-to-right mark (U+200E) on each side,
# so the token keeps its own direction: a stop code never splits, and a
# bracket stays on the side it belongs to. Applied where the text is read,
# not at each place it is shown, so it holds for every string and every value
# that gets interpolated into one.
#
# The mark is U+200E and not an isolate (U+2066 / U+2069): this window is
# drawn by GDI, which does not know the isolate characters and draws each of
# them as a visible empty box. Every number in an Arabic line came out
# surrounded by two boxes that overlapped the words beside them. U+200E is a
# real character in every font, has no width, and does the same job.
# =====================================================================
function Format-BidiText {
    param([string]$Text)

    if (-not $Text) { return $Text }
    if ($script:Lang -ne 'ar') { return $Text }

    # a {0} placeholder is never touched, or -f could not fill it afterwards
    $parts = [regex]::Split($Text, '(\{[0-9]+\})')
    $out = New-Object System.Text.StringBuilder
    foreach ($part in $parts) {
        if ($part -eq '') { continue }
        if ($part -match '^\{[0-9]+\}$') { $null = $out.Append($part); continue }
        $null = $out.Append((Format-BidiRun $part))
    }
    return $out.ToString()
}

function Format-BidiWhole {
    param([string]$Text)

    if (-not $Text) { return $Text }
    if ($script:Lang -ne 'ar') { return $Text }
    $LRM = [char]0x200E
    $clean = ([string]$Text).Replace([string]$LRM, '').Replace([string][char]0x2066, '').Replace([string][char]0x2069, '')
    return ([string]$LRM + $clean + [string]$LRM)
}

function Format-BidiRun {
    param([string]$Text)

    if (-not $Text) { return $Text }
    # English has nothing to isolate. Without this the control characters would
    # be written into an English line, where they are noise, not direction.
    if ($script:Lang -ne 'ar') { return $Text }

    $LRM = [char]0x200E
    $s = $Text.Replace([string]$LRM, '').Replace([string][char]0x2066, '').Replace([string][char]0x2069, '')
    $n = $s.Length
    if ($n -eq 0) { return $s }

    $techPunct = '._:/\%+#&-'
    $sb = New-Object System.Text.StringBuilder
    $i = 0
    while ($i -lt $n) {
        $c = $s[$i]
        $start = -1
        $end = -1

        # a bracketed group that holds only Latin, digits or punctuation
        if ($c -eq '(') {
            $j = $i + 1
            while ($j -lt $n -and $s[$j] -eq ' ') { $j = $j + 1 }
            if ($j -lt $n -and [char]::IsLetterOrDigit($s[$j]) -and [int]$s[$j] -lt 0x0590) {
                $k = $s.IndexOf(')', $j)
                if ($k -gt 0 -and ($k - $i) -le 60) {
                    $inner = $s.Substring($i, $k - $i + 1)
                    if (-not [regex]::IsMatch($inner, '[\u0600-\u06FF]')) {
                        $start = $i
                        $end = $k
                    }
                }
            }
        }

        # a bare Latin or numeric token
        if ($start -lt 0) {
            if ([char]::IsLetterOrDigit($c) -and [int]$c -lt 0x0590) {
                $start = $i
                $j = $i
                while ($j -lt $n) {
                    $ch = $s[$j]
                    $ok = ([char]::IsLetterOrDigit($ch) -and [int]$ch -lt 0x0590) -or ($techPunct.IndexOf($ch) -ge 0)
                    if (-not $ok) { break }
                    $j = $j + 1
                }
                $end = $j - 1
                # a full stop that ends the sentence is not part of the token
                if ($end -gt $start -and $s[$end] -eq '.') {
                    if (($end + 1) -ge $n -or $s[$end + 1] -eq ' ') { $end = $end - 1 }
                }
                # keep a phrase of Latin words together: "Windows Update"
                while (($end + 2) -lt $n -and $s[$end + 1] -eq ' ') {
                    $nx = $s[$end + 2]
                    if (-not ([char]::IsLetterOrDigit($nx) -and [int]$nx -lt 0x0590)) { break }
                    $k2 = $end + 2
                    while ($k2 -lt $n) {
                        $ch2 = $s[$k2]
                        $ok2 = ([char]::IsLetterOrDigit($ch2) -and [int]$ch2 -lt 0x0590) -or ($techPunct.IndexOf($ch2) -ge 0)
                        if (-not $ok2) { break }
                        $k2 = $k2 + 1
                    }
                    $end = $k2 - 1
                    if ($end -gt $start -and $s[$end] -eq '.') {
                        if (($end + 1) -ge $n -or $s[$end + 1] -eq ' ') { $end = $end - 1 }
                    }
                }
            }
        }

        if ($start -ge 0 -and $end -ge $start) {
            # The space between an Arabic word and a Latin one is the one place
            # where the reordering can eat the gap: a plain space there is
            # whitespace at the end of the Arabic run, and the renderer is free
            # to move it to the end of the line, which runs the two words into
            # each other ("إصلاحWindows Update"). A no-break space is not
            # whitespace to that rule, so the gap stays where it was written.
            if ($start -gt 0 -and $s[$start - 1] -eq ' ' -and $sb.Length -gt 0 -and $sb[$sb.Length - 1] -eq ' ') {
                $null = $sb.Remove($sb.Length - 1, 1)
                $null = $sb.Append([char]0x00A0)
            }
            $null = $sb.Append($LRM).Append($s.Substring($start, $end - $start + 1)).Append($LRM)
            $i = $end + 1
        } else {
            $null = $sb.Append($c)
            $i = $i + 1
        }
    }
    return $sb.ToString()
}

function T {
    param([string]$Key, [string]$Fallback = '')
    $e = $null
    try { $e = $script:Str[$Key] } catch { $e = $null }
    if ($null -eq $e) { if ($Fallback) { return $Fallback }; return $Key }
    $v = [string]$e[$script:Lang]
    if (-not $v) { $v = [string]$e['en'] }
    if (-not $v) { if ($Fallback) { return $Fallback }; return $Key }
    return (Format-BidiText $v)
}

function T-Fmt {
    param([string]$Key, [object[]]$Values)
    $t = T $Key
    if ($null -eq $Values -or $Values.Count -eq 0) { return $t }
    $out = $t
    try { $out = ($t -f $Values) } catch { $out = $t }
    return (Format-BidiText $out)
}

function Test-ArabicMode { return ($script:Lang -eq 'ar') }

# ---- designed health view ----
$script:Str['vd.ok'] = @{ en = 'Everything looks fine'; ar = 'كل حاجة باينة سليمة' }
$script:Str['vd.warn'] = @{ en = '{0} things worth a look'; ar = '{0} حاجات تستاهل نظرة' }
$script:Str['vd.warn1'] = @{ en = 'One thing worth a look'; ar = 'حاجة واحدة تستاهل نظرة' }
$script:Str['vd.warn2'] = @{ en = 'Two things worth a look'; ar = 'حاجتين تستاهل نظرة' }
$script:Str['vd.bad'] = @{ en = '{0} things need attention'; ar = '{0} حاجات محتاجة تدخل' }
$script:Str['vd.bad1'] = @{ en = 'One thing needs attention'; ar = 'حاجة واحدة محتاجة تدخل' }
$script:Str['vd.bad2'] = @{ en = 'Two things need attention'; ar = 'حاجتين محتاجين تدخل' }
$script:Str['vd.sub.ok'] = @{ en = 'Checked {0}. Nothing here needs you.'; ar = 'اتفحص {0}. مفيش حاجة محتاجة منك.' }
$script:Str['vd.sub.warn'] = @{ en = 'Checked {0}. Nothing is broken, but the points below are worth reading.'; ar = 'اتفحص {0}. مفيش حاجة بايظة، بس النقط اللي تحت تستاهل قراية.' }
$script:Str['vd.sub.bad'] = @{ en = 'Checked {0}. Start with the cards marked in red.'; ar = 'اتفحص {0}. ابدأ بالكروت المعلّمة بالأحمر.' }
$script:Str['vd.chip.ok'] = @{ en = 'Fine'; ar = 'سليم' }
$script:Str['vd.chip.warn'] = @{ en = 'Worth a look'; ar = 'يستاهل نظرة' }
$script:Str['vd.chip.bad'] = @{ en = 'Needs attention'; ar = 'محتاج تدخل' }
$script:Str['vd.chip.none'] = @{ en = 'No data'; ar = 'مفيش بيانات' }
$script:Str['vd.details'] = @{ en = 'Details'; ar = 'التفاصيل' }
$script:Str['diag.cardsFailed'] = @{ en = 'The cards could not be drawn on this PC. The list below is the same data. The full detail is in PCCare.log.'; ar = 'الكروت ماترسمتش على الجهاز ده. القايمة اللي تحت هي نفس البيانات. التفاصيل الكاملة في PCCare.log.' }
$script:Str['vd.hide'] = @{ en = 'Hide details'; ar = 'اقفل التفاصيل' }
$script:Str['vd.readonly'] = @{ en = 'Reading only. Nothing is changed unless you press something.'; ar = 'قراءة بس. مفيش أي حاجة بتتغير إلا لو إنت دوست بنفسك.' }
$script:Str['vd.elevated'] = @{ en = 'Running with administrator rights.'; ar = 'شغال بصلاحيات مسؤول.' }
$script:Str['vd.notElevated'] = @{ en = 'Some values need administrator rights. Use the button below.'; ar = 'فيه قيم محتاجة صلاحيات مسؤول. استخدم الزرار اللي تحت.' }
$script:Str['cd.disks'] = @{ en = 'Disks'; ar = 'الأقراص' }
$script:Str['cd.battery'] = @{ en = 'Battery'; ar = 'البطارية' }
$script:Str['cd.memory'] = @{ en = 'Memory'; ar = 'الرام' }
$script:Str['cd.freezes'] = @{ en = 'Freezes and crashes'; ar = 'التهنيج والكراش' }
$script:Str['cd.errors'] = @{ en = 'System errors'; ar = 'أخطاء النظام' }
$script:Str['cd.maint'] = @{ en = 'Maintenance'; ar = 'الصيانة' }
$script:Str['cd.temp'] = @{ en = 'Temperature'; ar = 'الحرارة' }
$script:Str['cd.wear'] = @{ en = 'Wear'; ar = 'الاستهلاك' }
$script:Str['cd.health'] = @{ en = 'Health'; ar = 'الحالة' }
$script:Str['cd.powerOn'] = @{ en = 'Power-on'; ar = 'ساعات التشغيل' }
$script:Str['cd.readErr'] = @{ en = 'Read errors'; ar = 'أخطاء قراءة' }
$script:Str['cd.writeErr'] = @{ en = 'Write errors'; ar = 'أخطاء كتابة' }
$script:Str['cd.capacity'] = @{ en = 'Capacity'; ar = 'السعة' }
$script:Str['cd.design'] = @{ en = 'Design capacity'; ar = 'السعة الأصلية' }
$script:Str['cd.full'] = @{ en = 'Full charge'; ar = 'الشحنة الكاملة' }
$script:Str['cd.battHealth'] = @{ en = 'Battery health'; ar = 'صحة البطارية' }
$script:Str['cd.cycles'] = @{ en = 'Cycles'; ar = 'دورات الشحن' }
$script:Str['cd.charge'] = @{ en = 'Charge now'; ar = 'الشحن دلوقتي' }
$script:Str['cd.total'] = @{ en = 'Total'; ar = 'الإجمالي' }
$script:Str['cd.modules'] = @{ en = 'Modules'; ar = 'الشرائح' }
$script:Str['cd.speed'] = @{ en = 'Speed'; ar = 'السرعة' }
$script:Str['cd.records'] = @{ en = 'Records'; ar = 'الحوادث' }
$script:Str['cd.lastStop'] = @{ en = 'Last stop'; ar = 'آخر وقفة' }
$script:Str['cd.critical'] = @{ en = 'Critical'; ar = 'جسيم' }
$script:Str['cd.errorsCount'] = @{ en = 'Errors'; ar = 'أخطاء' }
$script:Str['cd.topSource'] = @{ en = 'Top source'; ar = 'أكتر مصدر' }
$script:Str['cd.days'] = @{ en = 'Days'; ar = 'أيام' }
$script:Str['cd.notRun'] = @{ en = 'Not run yet'; ar = 'لسه ماتشغلتش' }
$script:Str['cd.hours'] = @{ en = 'h'; ar = 'ساعة' }
$script:Str['cd.years'] = @{ en = 'y'; ar = 'سنة' }
$script:Str['cd.disksNote'] = @{ en = 'Windows reports what it reports; the rest is marked honestly.'; ar = 'ويندوز بيبلّغ عن اللي بيبلّغ عنه؛ والباقي مكتوب بصراحة.' }
$script:Str['cd.noSmart'] = @{ en = 'This drive did not answer when the tool asked it for its hours and its error counts. Those stay unknown rather than guessed.'; ar = 'القرص ده ماردش لما الأداة سألته عن ساعات تشغيله وعدد أخطائه. الحاجات دي بتفضل مجهولة بدل ما تتخمّن.' }
$script:Str['cd.needAdmin'] = @{ en = 'Reading these numbers needs administrator rights, and this run does not have them.'; ar = 'قراية الأرقام دي محتاجة صلاحيات مسؤول، والتشغيل الحالي من غيرها.' }
$script:Str['cd.tried'] = @{ en = 'Tried: {0}'; ar = 'اللي اتجرب: {0}' }
$script:Str['cd.pathCounters'] = @{ en = 'Windows storage counters'; ar = 'عدّادات التخزين في ويندوز' }
$script:Str['cd.pathNvme'] = @{ en = 'the health log inside the drive (NVMe)'; ar = 'سجل الصحة اللي جوه القرص (NVMe)' }
$script:Str['cd.pathAta'] = @{ en = 'the SMART data inside the drive (ATA)'; ar = 'بيانات SMART اللي جوه القرص (ATA)' }
$script:Str['cd.pathOk'] = @{ en = 'answered'; ar = 'ردّ' }
$script:Str['cd.pathBlank'] = @{ en = 'no value'; ar = 'مفيش قيمة' }
$script:Str['cd.pathErr'] = @{ en = 'error: {0}'; ar = 'خطأ: {0}' }
$script:Str['cd.pathSkip'] = @{ en = 'not tried: {0}'; ar = 'ماتجربش: {0}' }
$script:Str['cd.probeSame'] = @{ en = 'Before Windows asked for administrator rights, the same read returned: {0}'; ar = 'قبل ما ويندوز يطلب صلاحيات مسؤول، نفس القراءة رجّعت: {0}' }
$script:Str['cd.probeNone'] = @{ en = 'This run started with administrator rights, so there is no non-elevated attempt to compare with.'; ar = 'التشغيل ده بدأ بصلاحيات مسؤول، فمفيش محاولة من غير صلاحيات تتقارن بيها.' }
$script:Str['cd.via'] = @{ en = '{0}  ({1})'; ar = '{0}  ({1})' }
$script:Str['cd.srcCounters'] = @{ en = 'Windows storage counters'; ar = 'عدّادات التخزين في ويندوز' }
$script:Str['cd.srcNvme'] = @{ en = 'the NVMe health log 0x02'; ar = 'سجل صحة NVMe رقم 0x02' }
$script:Str['cd.srcAta'] = @{ en = 'ATA SMART attribute {0}'; ar = 'SMART attribute {0} على القرص' }
$script:Str['cd.unsafe'] = @{ en = 'Unsafe shutdowns'; ar = 'قفلات غير آمنة' }
$script:Str['cd.mediaErr'] = @{ en = 'Media errors'; ar = 'أخطاء الوسيط' }
$script:Str['cd.realloc'] = @{ en = 'Reallocated sectors'; ar = 'قطاعات اتعاد تخصيصها' }
$script:Str['cd.reported'] = @{ en = 'Reported uncorrectable'; ar = 'أخطاء مش متصححة (187)' }
$script:Str['cd.cmdTimeout'] = @{ en = 'Command timeouts'; ar = 'أوامر خدت وقت زيادة' }
$script:Str['cd.pending'] = @{ en = 'Pending sectors'; ar = 'قطاعات معلقة' }
$script:Str['cd.offlineUnc'] = @{ en = 'Offline uncorrectable'; ar = 'أخطاء مش متصححة أوفلاين' }
$script:Str['cd.readErrUnc'] = @{ en = 'Read errors, uncorrected'; ar = 'أخطاء قراءة مش متصححة' }
$script:Str['cd.writeErrUnc'] = @{ en = 'Write errors, uncorrected'; ar = 'أخطاء كتابة مش متصححة' }
$script:Str['cd.ataUnit'] = @{ en = 'The drive reports this as its own SMART attribute 9. The maker sets that unit, and on most drives it is hours.'; ar = 'القرص بيبلّغ عنها كـ SMART attribute 9 بتاعه. الوحدة بتحددها الشركة المصنّعة، وفي أغلب الأقراص هي ساعات.' }
$script:Str['cd.nvmeUnit'] = @{ en = 'Read from the drive''s own health log: the number the drive keeps about itself.'; ar = 'متقراة من سجل الصحة اللي جوه القرص: الرقم اللي القرص بيحتفظ بيه عن نفسه.' }
$script:Str['cd.noneTried'] = @{ en = 'no value'; ar = 'مفيش قيمة' }
$script:Str['grp.drive'] = @{ en = 'From the drive itself'; ar = 'من القرص نفسه' }
$script:Str['grp.windows'] = @{ en = 'From Windows'; ar = 'من ويندوز' }
$script:Str['grp.battery'] = @{ en = 'From the battery report'; ar = 'من تقرير البطارية' }
$script:Str['grp.modules'] = @{ en = 'The memory modules'; ar = 'شرائح الرام' }
$script:Str['grp.log'] = @{ en = 'From the System log'; ar = 'من لوج النظام' }
$script:Str['cd.free'] = @{ en = 'Free'; ar = 'الفاضي' }
$script:Str['cd.freeLow'] = @{ en = 'Only {0} GB is free on this drive. A full system drive is the most common reason a PC feels slow.'; ar = 'فاضل {0} جيجا بس على القرص ده. القرص اللي بيمتلي هو أكتر سبب مخلي الكمبيوتر يبقى بطيء.' }
$script:Str['cd.freeLowPct'] = @{ en = 'Only {0}% of this drive is free. A full system drive is the most common reason a PC feels slow.'; ar = '{0}% بس من القرص فاضي. القرص اللي بيمتلي هو أكتر سبب مخلي الكمبيوتر يبقى بطيء.' }
$script:Str['cd.freeOk'] = @{ en = '{0} GB free of {1} GB.'; ar = '{0} جيجا فاضية من {1} جيجا.' }
$script:Str['cd.pc'] = @{ en = 'This PC'; ar = 'الكمبيوتر ده' }
$script:Str['act.free'] = @{ en = 'Free up space'; ar = 'فضّي مساحة' }
$script:Str['act.freeWhy'] = @{ en = 'Opens Maintenance with the temporary folders already ticked. Nothing is deleted until you press the button there.'; ar = 'بيفتح الصيانة والفولدرات المؤقتة متعلّمة جاهزة. مفيش أي حاجة بتتمسح غير لما تدوس الزرار هناك.' }
$script:Str['act.bitlocker'] = @{ en = 'Open encryption setup'; ar = 'افتح إعداد التشفير' }
$script:Str['act.bitlockerWhy'] = @{ en = 'Opens the Windows page and stops there. Turning encryption on is your decision: it locks the disk behind a key you have to keep.'; ar = 'بيفتح صفحة ويندوز ويقف عند كده. تشغيل التشفير قرارك إنت: بيقفل القرص ورا مفتاح لازم تحتفظ بيه.' }
$script:Str['act.maint'] = @{ en = 'Run the check'; ar = 'ابدأ الفحص' }
$script:Str['act.maintWhy'] = @{ en = 'Runs the system file check, the disk check and the cleanup scan, and reports what they found.'; ar = 'بيشغّل فحص ملفات النظام وفحص القرص وفحص التنظيف، وبيقول لقى إيه.' }
$script:Str['act.checkupdate'] = @{ en = 'Check for updates'; ar = 'اتأكد من التحديث' }
$script:Str['act.checkupdateWhy'] = @{ en = 'Asks GitHub for the newest version now and tells you the answer. Nothing is downloaded or installed by itself.'; ar = 'بيسأل GitHub على آخر نسخة دلوقتي ويقولك النتيجة. مفيش حاجة بتتنزّل أو بتتثبّت لوحدها.' }
$script:Str['upd.checkTitle'] = @{ en = 'Check for updates'; ar = 'التأكد من التحديث' }
$script:Str['upd.checking'] = @{ en = 'Checking...'; ar = 'بيتأكد…' }
$script:Str['upd.checkingLine'] = @{ en = 'Asking GitHub for the newest version...'; ar = 'بسأل GitHub على آخر نسخة…' }
$script:Str['upd.checkingLong'] = @{ en = 'Still asking GitHub ({0} seconds)...'; ar = 'لسه بسأل GitHub ({0} ثانية)…' }
$script:Str['upd.checkCurrent'] = @{ en = 'Up to date. GitHub has {0} and this copy is {1}.'; ar = 'إنت على آخر نسخة. GitHub عنده {0}، واللي عندك {1}.' }
$script:Str['upd.checkNewer'] = @{ en = 'A newer version is on GitHub: {0}. This copy is {1}. The Download update button at the top of the window now offers it; nothing is installed unless you press it.'; ar = 'فيه نسخة أحدث على GitHub: {0}. اللي عندك {1}. زرار «نزّل التحديث» فوق في النافذة بقى بيوفرها؛ مفيش حاجة بتتثبّت غير لما تدوس عليه.' }
$script:Str['upd.checkFailed'] = @{ en = 'The check did not finish: {0}'; ar = 'التأكد ماخلصش: {0}' }
$script:Str['upd.checkNoAnswer'] = @{ en = 'GitHub did not answer within {0} seconds, so there is no answer either way. Try again in a minute.'; ar = 'GitHub ماردّش في {0} ثانية، فمفيش جواب لا بنعم ولا بلا. جرّب تاني بعد دقيقة.' }
$script:Str['upd.checkBusy'] = @{ en = 'A check is already running. Give it a moment.'; ar = 'فيه تأكد شغال خلاص. استنى لحظة.' }
$script:Str['upd.checkNoStart'] = @{ en = 'The check could not start: {0}'; ar = 'التأكد ماعرفش يبدأ: {0}' }
$script:Str['upd.badAnswer'] = @{ en = 'GitHub answered with something that could not be read.'; ar = 'GitHub ردّ بحاجة ماعرفتش أقراها.' }
$script:Str['cd.lastCheck'] = @{ en = 'Last check: GitHub had {0}, on {1}.'; ar = 'آخر تأكد: GitHub كان عنده {0}، بتاريخ {1}.' }
$script:Str['cd.lastCheckNoTime'] = @{ en = 'Last check: GitHub had {0}.'; ar = 'آخر تأكد: GitHub كان عنده {0}.' }
$script:Str['act.inTool'] = @{ en = 'In the tool: {0}'; ar = 'في الأداة: {0}' }
$script:Str['cd.version'] = @{ en = 'Version'; ar = 'النسخة' }
$script:Str['tab.devices'] = @{ en = 'Devices'; ar = 'الأجهزة' }
$script:Str['tab.health'] = @{ en = 'Health'; ar = 'الصحة' }
$script:Str['tab.maint'] = @{ en = 'Maintenance'; ar = 'الصيانة' }
$script:Str['tab.report'] = @{ en = 'Report'; ar = 'التقرير' }
$script:Str['rep.card'] = @{ en = 'The report'; ar = 'التقرير' }
$script:Str['rep.cardLine'] = @{ en = 'One page with everything this program read: the devices and their drivers, the health of the disks, the battery and the memory, what it could not read and why. It opens in your browser and it is saved next to the program, so you can send it or keep it.'; ar = 'صفحة واحدة فيها كل اللي البرنامج قريه: الأجهزة ودرايفراتها، وصحة الأقراص والبطارية والرام، واللي مقدرش يقراه وليه. بتفتح في المتصفح وبتتحفظ جنب البرنامج، فتقدر تبعتها أو تحتفظ بيها.' }
$script:Str['rep.openFolder'] = @{ en = 'Open the folder'; ar = 'افتح الفولدر' }
$script:Str['rep.maker'] = @{ en = 'maker'; ar = 'الصانع' }
$script:Str['menu.pageVendor'] = @{ en = 'Open the {0} driver page'; ar = 'افتح صفحة درايفر {0}' }
$script:Str['menu.pageWhere'] = @{ en = 'Where does the {0} driver come from?'; ar = 'درايفر {0} جاي منين؟' }
$script:Str['fix.errPrepare'] = @{ en = 'The step could not be prepared: {0}'; ar = 'الخطوة ماعرفتش تتجهز: {0}' }
$script:Str['fix.errRefused'] = @{ en = 'The administrator prompt was refused, so nothing was changed.'; ar = 'طلب صلاحيات المسؤول اترفض، فمفيش أي حاجة اتغيرت.' }
$script:Str['fix.errStart'] = @{ en = 'The step could not start: {0}'; ar = 'الخطوة ماعرفتش تبدأ: {0}' }
$script:Str['fix.errNoResult'] = @{ en = 'The step finished but wrote no result. Open the log for the detail.'; ar = 'الخطوة خلصت بس مكتبتش نتيجة. افتح اللوج للتفاصيل.' }
$script:Str['ui.noTech'] = @{ en = 'No technical details were recorded for this check.'; ar = 'مفيش تفاصيل تقنية اتسجلت في الفحص ده.' }
$script:Str['dev.codeSuffix'] = @{ en = ' (code {0})'; ar = ' (كود {0})' }
$script:Str['dev.sumDevices'] = @{ en = 'Devices: {0}'; ar = 'الأجهزة: {0}' }
$script:Str['dev.sumProblem'] = @{ en = 'With a problem: {0}'; ar = 'فيها مشكلة: {0}' }
$script:Str['dev.sumOff'] = @{ en = 'Turned off: {0}'; ar = 'متوقفة: {0}' }
$script:Str['dev.sumUnknown'] = @{ en = 'No status reported: {0}'; ar = 'مش مبلّغة عن حالتها: {0}' }
$script:Str['dev.sumUpdates'] = @{ en = 'Updates waiting: {0}'; ar = 'تحديثات مستنية: {0}' }
$script:Str['sample.ok'] = @{ en = 'Sample device (working)'; ar = 'جهاز عيّنة (شغال)' }
$script:Str['sample.problem'] = @{ en = 'Sample device (faulty)'; ar = 'جهاز عيّنة (فيه مشكلة)' }
$script:Str['sample.off'] = @{ en = 'Sample device (turned off)'; ar = 'جهاز عيّنة (متوقف)' }
$script:Str['sample.unknown'] = @{ en = 'Sample device (not reporting)'; ar = 'جهاز عيّنة (مش مبلّغة)' }
$script:Str['dev.sumNone'] = @{ en = 'No devices read yet.'; ar = 'لسه مفيش أجهزة اتقريت.' }
$script:Str['dev.sumEmpty'] = @{ en = 'The device list came back empty. The line at the bottom says why.'; ar = 'قايمة الأجهزة رجعت فاضية. السطر اللي تحت بيقول ليه.' }
$script:Str['status.noDevices'] = @{ en = 'No devices were read. {0}'; ar = 'مفيش أجهزة اتقريت. {0}' }
$script:Str['dev.notYet'] = @{ en = 'Not read yet. '; ar = 'لسه ما اتقرتش. ' }
$script:Str['dev.emptyBody'] = @{ en = '{0} Asking again by itself; the button below asks now. The log has the full reason.'; ar = '{0} بسأل تاني كل شوية؛ والزرار اللي تحت بيسأل حالاً. السبب الكامل في اللوج.' }
$script:Str['dev.asking'] = @{ en = 'Asking Windows again...'; ar = 'بسأل ويندوز تاني...' }
$script:Str['btn.devAgain'] = @{ en = 'Ask again'; ar = 'اسأل تاني' }
$script:Str['read.present'] = @{ en = 'device list'; ar = 'قايمة الأجهزة' }
$script:Str['read.signed'] = @{ en = 'driver list'; ar = 'قايمة التعريفات' }
$script:Str['read.entities'] = @{ en = 'device record list'; ar = 'سجلات الأجهزة' }
$script:Str['read.cim'] = @{ en = 'machine details'; ar = 'بيانات الجهاز' }
$script:Str['status.whyFailed'] = @{ en = 'Windows would not answer the {0} query: {1}.'; ar = 'ويندوز ماردّش على {0}: {1}.' }
$script:Str['status.whyFailedShort'] = @{ en = 'Windows would not answer the {0} query.'; ar = 'ويندوز ماردّش على {0}.' }
$script:Str['status.whyNever'] = @{ en = 'The {0} query was never asked, so this is not an answer from Windows. The log has the detail.'; ar = 'ما سألتش ويندوز عن {0} خالص، فده مش جواب منه. التفاصيل في اللوج.' }
$script:Str['status.whyNeverShort'] = @{ en = 'The {0} query was never asked.'; ar = 'ما سألتش ويندوز عن {0} خالص.' }
$script:Str['status.whyEmpty'] = @{ en = 'Windows answered, but with no devices at all.'; ar = 'ويندوز ردّ، بس من غير أي أجهزة.' }
$script:Str['rep.lastOne'] = @{ en = 'The last report was made {0}.'; ar = 'آخر تقرير اتعمل {0}.' }
$script:Str['rep.noneYet'] = @{ en = 'No report has been made yet.'; ar = 'لسه مفيش تقرير اتعمل.' }
$script:Str['snap.batt'] = @{ en = 'Battery health went from {0}% to {1}% since the last check.'; ar = 'صحة البطارية نزلت من {0}% لـ{1}% من آخر فحص.' }
$script:Str['snap.battUp'] = @{ en = 'Battery health reads {1}% now, up from {0}% at the last check.'; ar = 'صحة البطارية بقت {1}% بعد ما كانت {0}% في آخر فحص.' }
$script:Str['snap.freeDown'] = @{ en = 'Free space went down {0} GB since the last check.'; ar = 'المساحة الفاضية قلت {0} جيجا من آخر فحص.' }
$script:Str['snap.freeUp'] = @{ en = 'Free space went up {0} GB since the last check.'; ar = 'المساحة الفاضية زادت {0} جيجا من آخر فحص.' }
$script:Str['snap.crashOne'] = @{ en = 'One new crash since the last check, on {0}.'; ar = 'فيه قفلة جديدة واحدة من آخر فحص، يوم {0}.' }
$script:Str['snap.crashMany'] = @{ en = 'New crashes since the last check: {0}. The last was on {1}.'; ar = 'قفلات جديدة من آخر فحص: {0}. آخرهم يوم {1}.' }
$script:Str['snap.media'] = @{ en = 'New media errors reported by the drive since the last check: {0}.'; ar = 'أخطاء وسيط جديدة بلّغ عنها القرص من آخر فحص: {0}.' }
$script:Str['snap.defOff'] = @{ en = 'Real-time protection was on at the last check and is off now.'; ar = 'الحماية اللحظية كانت شغالة في آخر فحص وبقت مقفولة دلوقتي.' }
$script:Str['snap.defOn'] = @{ en = 'Real-time protection is on again.'; ar = 'الحماية اللحظية رجعت شغالة.' }
$script:Str['snap.blOn'] = @{ en = 'Disk encryption is on now; it was off at the last check.'; ar = 'تشفير القرص شغال دلوقتي، وكان مقفول في آخر فحص.' }
$script:Str['snap.blOff'] = @{ en = 'Disk encryption is off now; it was on at the last check.'; ar = 'تشفير القرص مقفول دلوقتي، وكان شغال في آخر فحص.' }
$script:Str['sample.battery'] = @{ en = 'Sample battery'; ar = 'بطارية نموذج' }
$script:Str['sample.start1'] = @{ en = 'Contoso Sync'; ar = 'كونتوسو سينك' }
$script:Str['sample.start2'] = @{ en = 'Fabrikam Updater'; ar = 'فابريكام أبديتر' }
$script:Str['sample.start3'] = @{ en = 'Northwind Tray'; ar = 'نورثويند تري' }
$script:Str['sample.start4'] = @{ en = 'Old Game Launcher'; ar = 'لانشر لعبة قديم' }
$script:Str['start.item'] = @{ en = '{0}  ·  {1}  ·  {2}'; ar = '{0}  ·  {1}  ·  {2}' }
$script:Str['start.on'] = @{ en = 'starts with the PC'; ar = 'بيقوم مع الجهاز' }
$script:Str['start.off'] = @{ en = 'turned off'; ar = 'متقفّل' }
$script:Str['start.noPub'] = @{ en = 'publisher not stated'; ar = 'الشركة مش مكتوبة' }
$script:Str['start.more'] = @{ en = 'and {0} more in Task Manager.'; ar = 'و{0} كمان في Task Manager.' }
$script:Str['cd.timeLeft'] = @{ en = 'Time left'; ar = 'الوقت الباقي' }
$script:Str['cd.min'] = @{ en = 'min'; ar = 'دقيقة' }
$script:Str['cd.noTime'] = @{ en = 'Windows is not reporting a time left right now, so there is no number to show.'; ar = 'ويندوز مش بيقول الوقت الباقي دلوقتي، فمفيش رقم أوريه.' }
$script:Str['start.count'] = @{ en = 'Startup apps'; ar = 'برامج بتقوم مع الجهاز' }
$script:Str['start.line'] = @{ en = '{0} programs start with this PC. This is a view, not a switch: Windows lists them in Task Manager, on the Startup tab, and that is where they are turned off.'; ar = 'البرامج اللي بتقوم مع الجهاز: {0}. دي عرض مش زرار: ويندوز بيعرضهم في Task Manager في تاب Startup، وهناك بتتقفل.' }
$script:Str['start.line1'] = @{ en = 'One program starts with this PC. This is a view, not a switch: Windows lists it in Task Manager, on the Startup tab, and that is where it is turned off.'; ar = 'برنامج واحد بيقوم مع الجهاز. دي عرض مش زرار: ويندوز بيعرضه في Task Manager في تاب Startup، وهناك بيتقفل.' }
$script:Str['start.none'] = @{ en = 'Nothing is set to start with this PC.'; ar = 'مفيش حاجة مضبوطة تقوم مع الجهاز.' }
$script:Str['start.unknown'] = @{ en = 'The startup list could not be read on this PC, so the number is unknown, not zero.'; ar = 'قايمة اللي بيقوم مع الجهاز مقدرتش تتقري على الكمبيوتر ده، فالرقم مجهول مش صفر.' }
$script:Str['act.taskmgr'] = @{ en = 'Open Task Manager'; ar = 'افتح Task Manager' }
$script:Str['act.taskmgrWhy'] = @{ en = 'Opens Task Manager. The Startup tab there is where programs are turned off; this program only counts them.'; ar = 'بيفتح Task Manager. تاب Startup هناك هو اللي بتتقفل منه البرامج؛ البرنامج ده بيعدّهم بس.' }
$script:Str['install.pressed'] = @{ en = 'Install pressed. Ticked updates: {0}. Asking Windows for permission.'; ar = 'دوست تثبيت. التحديثات المتعلّمة: {0}. بسأل ويندوز على الصلاحية.' }
$script:Str['install.nothingTicked'] = @{ en = 'Nothing is ticked. Tick an update first, then press Install.'; ar = 'مفيش حاجة متعلّمة. علّم تحديث الأول وبعدين دوس تثبيت.' }
$script:Str['install.noStartTitle'] = @{ en = 'The install did not start'; ar = 'التثبيت مابدأش' }
$script:Str['install.noStartBusy'] = @{ en = 'Something else is still running in this program. Wait for it to finish, then press Install again.'; ar = 'فيه حاجة تانية لسه شغالة في البرنامج. استنى تخلص وبعدين دوس تثبيت تاني.' }
$script:Str['install.noStartScript'] = @{ en = 'PCCare.ps1 is not next to the program, and the background step needs it. Keep PCCare.ps1 in the same folder as PCCare.exe.'; ar = 'PCCare.ps1 مش جنب البرنامج، والخطوة اللي في الخلفية محتاجاه. سيب PCCare.ps1 في نفس فولدر PCCare.exe.' }
$script:Str['install.noStartPerm'] = @{ en = 'Windows did not give the permission the install needs, so nothing was installed. Press Install again and choose Yes on the Windows prompt.'; ar = 'ويندوز مدّاش الصلاحية اللي التثبيت محتاجها، فمفيش أي حاجة اتثبتت. دوس تثبيت تاني واختار أيوه في رسالة ويندوز.' }
$script:Str['install.noStartOther'] = @{ en = 'The background step could not be started: {0}'; ar = 'الخطوة اللي في الخلفية ماعرفتش تبدأ: {0}' }
$script:Str['install.running'] = @{ en = 'The install is running in the background. Windows may ask for permission; this window keeps working.'; ar = 'التثبيت شغال في الخلفية. ويندوز ممكن يطلب صلاحية؛ النافذة دي شغالة عادي.' }
$script:Str['install.waiting'] = @{ en = 'Waiting for the install to finish...'; ar = 'مستني التثبيت يخلص...' }
$script:Str['menu.installTicked'] = @{ en = 'Install the ticked updates'; ar = 'ثبّت التحديثات المتعلّمة' }
$script:Str['menu.installTickedN'] = @{ en = 'Install the ticked updates ({0})'; ar = 'ثبّت التحديثات المتعلّمة ({0})' }







$script:Str['ui.failed'] = @{ en = 'This screen could not be drawn on this PC'; ar = 'الشاشة دي ماترسمتش على الكمبيوتر ده' }
$script:Str['ui.failedHint'] = @{ en = 'The rest of the program still works, and the reason is in the log. You can open this screen in its own window, or try drawing it again.'; ar = 'باقي البرنامج شغال عادي، والسبب مكتوب في اللوج. تقدر تفتح الشاشة دي في نافذة لوحدها، أو تجرب ترسمها تاني.' }
$script:Str['ui.openWindow'] = @{ en = 'Open it in its own window'; ar = 'افتحها في نافذة لوحدها' }
$script:Str['ui.retry'] = @{ en = 'Draw it again'; ar = 'ارسمها تاني' }
$script:Str['frz.groupEpisodes'] = @{ en = 'Each stop, and what was recorded'; ar = 'كل قفلة واللي اتسجل معاها' }
$script:Str['frz.rowWhat'] = @{ en = 'The log line'; ar = 'سطر اللوج' }
$script:Str['frz.rowPower'] = @{ en = 'Power at the stop'; ar = 'الكهربا وقت القفلة' }
$script:Str['frz.rowCause'] = @{ en = 'What happened'; ar = 'اللي حصل' }
$script:Str['wu.statusTitle'] = @{ en = 'What Windows Update itself recorded'; ar = 'اللي Windows Update نفسه سجله' }
$script:Str['wu.status.ok'] = @{ en = 'The last successful check was {0}, with no failures in the last 14 days.'; ar = 'آخر فحص نجح كان {0}، ومفيش فشل في آخر 14 يوم.' }
$script:Str['wu.status.warn'] = @{ en = 'Failed attempts in the last 14 days: {0}. The last successful check was {1}.'; ar = 'محاولات فاشلة في آخر 14 يوم: {0}. آخر فحص نجح كان {1}.' }
$script:Str['wu.status.none'] = @{ en = 'Windows Update has not recorded a check on this PC, so there is nothing to say about it.'; ar = 'Windows Update مسجلش أي فحص على الكمبيوتر ده، فمفيش حاجة تتقال عنه.' }
$script:Str['wu.ageToday'] = @{ en = 'today'; ar = 'النهاردة' }
$script:Str['wu.ageYesterday'] = @{ en = 'yesterday'; ar = 'امبارح' }
$script:Str['wu.ageDays'] = @{ en = '{0} days ago'; ar = 'من {0} يوم' }
$script:Str['wu.ageUnknown'] = @{ en = 'not recorded'; ar = 'مش مسجل' }
$script:Str['rep.wuFails'] = @{ en = 'Failed attempts in 14 days: {0}'; ar = 'محاولات فاشلة في 14 يوم: {0}' }
$script:Str['wu.factName'] = @{ en = 'Windows Update: last successful check'; ar = 'Windows Update: آخر فحص نجح' }
$script:Str['wu.factMeaning'] = @{ en = 'The last time Windows Update finished a check with nothing wrong. A stopped update service is not a fault: on Windows 10 and 11 these services start when they are needed and sit stopped the rest of the time.'; ar = 'آخر مرة Windows Update خلّص فحص من غير مشكلة. الخدمة واقفة مش عيب: في ويندوز 10 و11 الخدمات دي بتقوم لما تحتاجها وبتقعد واقفة باقي الوقت.' }
$script:Str['btn.installN'] = @{ en = 'Install selected ({0})'; ar = 'ثبّت المختار ({0})' }
$script:Str['dev.whyUpdate'] = @{ en = 'Update available'; ar = 'فيه تحديث متاح' }
$script:Str['stv.ok'] = @{ en = 'OK'; ar = 'سليم' }
$script:Str['stv.error'] = @{ en = 'Needs attention'; ar = 'محتاج تدخل' }
$script:Str['stv.degraded'] = @{ en = 'Working, but not fully'; ar = 'شغال بس مش كامل' }
$script:Str['stv.disabled'] = @{ en = 'Turned off'; ar = 'متوقف' }
$script:Str['stv.unknown'] = @{ en = 'Not reporting'; ar = 'مش مبلّغة' }
$script:Str['pb.1'] = @{ en = 'This device is not set up yet'; ar = 'الجهاز ده لسه مظبوطش' }
$script:Str['pb.10'] = @{ en = 'Windows could not start this device'; ar = 'ويندوز مقدرش يشغّل الجهاز ده' }
$script:Str['pb.12'] = @{ en = 'Two devices are asking for the same resource'; ar = 'جهازين بيطلبوا نفس المورد' }
$script:Str['pb.14'] = @{ en = 'It needs a restart to finish'; ar = 'محتاج ريستارت علشان يخلص' }
$script:Str['pb.18'] = @{ en = 'Its driver needs to be installed again'; ar = 'الدرايفر بتاعه محتاج يتثبت تاني' }
$script:Str['pb.21'] = @{ en = 'Windows is about to remove it'; ar = 'ويندوز هيزيله' }
$script:Str['pb.22'] = @{ en = 'It is turned off'; ar = 'الجهاز متوقف' }
$script:Str['pb.24'] = @{ en = 'It is not connected'; ar = 'الجهاز مش موصول' }
$script:Str['pb.28'] = @{ en = 'Its driver is not installed'; ar = 'الدرايفر بتاعه مش مثبت' }
$script:Str['pb.31'] = @{ en = 'Windows could not add this device'; ar = 'ويندوز مقدرش يضيف الجهاز ده' }
$script:Str['pb.37'] = @{ en = 'Its driver would not start'; ar = 'الدرايفر بتاعه مش عارف يبدأ' }
$script:Str['pb.39'] = @{ en = 'Its driver is damaged or missing'; ar = 'الدرايفر بتاعه تالف أو ناقص' }
$script:Str['pb.41'] = @{ en = 'The driver loaded, but the device did not start'; ar = 'الدرايفر اتحمّل بس الجهاز ماشتغلش' }
$script:Str['pb.43'] = @{ en = 'The device stopped after it started'; ar = 'الجهاز وقف بعد ما اشتغل' }
$script:Str['pb.45'] = @{ en = 'It is not connected right now'; ar = 'مش موصول دلوقتي' }
$script:Str['pb.48'] = @{ en = 'Windows blocked its driver'; ar = 'ويندوز منع الدرايفر بتاعه' }
$script:Str['pb.52'] = @{ en = 'Its driver is not signed'; ar = 'الدرايفر بتاعه مش موقّع' }
$script:Str['status.updatesSummary'] = @{ en = 'Updates available from Windows Update: {0}'; ar = 'التحديثات المتاحة من Windows Update: {0}' }
$script:Str['status.wuFailed'] = @{ en = 'Windows Update could not be searched.'; ar = 'مقدرتش أسأل Windows Update.' }


$script:Str['rep.makeNew'] = @{ en = 'Make a new report'; ar = 'اعمل تقرير جديد' }
$script:Str['rep.privacy'] = @{ en = 'This report is built from what Windows reports about this PC. It contains no files, no passwords and no personal documents. To keep it or send it, print it or save it as PDF from your browser.'; ar = 'التقرير ده مبني على اللي ويندوز بيقوله عن الكمبيوتر. مفيش فيه ملفات ولا باسوردات ولا مستندات شخصية. علشان تحتفظ بيه أو تبعته، اطبعه أو احفظه PDF من المتصفح.' }
$script:Str['cd.hoursMonths'] = @{ en = '{0} hours of use, about {1} months'; ar = '{0} ساعة استخدام، يعني حوالي {1} شهر' }




$script:Str['cd.uptime'] = @{ en = 'Running for'; ar = 'شغال من' }
$script:Str['cd.uptimeDays'] = @{ en = '{0} days'; ar = '{0} يوم' }
$script:Str['cd.uptimeHours'] = @{ en = '{0} hours'; ar = '{0} ساعة' }
$script:Str['cd.uptimeLine'] = @{ en = 'Windows has been running for {0} without a real restart.'; ar = 'ويندوز شغال بقاله {0} من غير ريستارت حقيقي.' }
$script:Str['cd.fastStartup'] = @{ en = 'Fast Startup is on, so shutting down and starting again does not count as a restart. Use Restart to clear the memory properly.'; ar = 'خاصية Fast Startup شغالة، فإنت لما تقفل الجهاز وتفتحه تاني ده مش ريستارت حقيقي. استخدم Restart علشان الرام تتفضى فعلاً.' }
$script:Str['cd.defender'] = @{ en = 'Defender'; ar = 'الحماية' }
$script:Str['cd.defenderOn'] = @{ en = 'On'; ar = 'شغالة' }
$script:Str['cd.defenderOff'] = @{ en = 'Off'; ar = 'مقفولة' }
$script:Str['cd.bitlocker'] = @{ en = 'Disk encryption'; ar = 'تشفير القرص' }
$script:Str['cd.bitlockerOn'] = @{ en = 'On'; ar = 'شغال' }
$script:Str['cd.bitlockerOff'] = @{ en = 'Off'; ar = 'مقفول' }
$script:Str['cd.bitlockerUnknown'] = @{ en = 'Unknown'; ar = 'مش معروف' }
$script:Str['cd.secLine'] = @{ en = 'Real-time protection is {0}. Disk encryption is {1}.'; ar = 'الحماية اللحظية {0}. تشفير القرص {1}.' }
$script:Str['cd.secWarn'] = @{ en = 'Real-time protection is off. Windows Defender is the built-in protection and it is meant to be on.'; ar = 'الحماية اللحظية مقفولة. Windows Defender هي الحماية اللي جوه ويندوز والمفروض تكون شغالة.' }
$script:Str['cd.secOk'] = @{ en = 'The basics are on: real-time protection is on and the disk is encrypted.'; ar = 'الأساسيات شغالة: الحماية اللحظية شغالة والقرص مشفّر.' }
$script:Str['cd.secNoBL'] = @{ en = 'Real-time protection is on. Disk encryption is off, which matters if the laptop can be lost or stolen.'; ar = 'الحماية اللحظية شغالة. تشفير القرص مقفول، وده بيفرق لو اللابتوب ممكن يتفقد أو يتسرق.' }

$script:Str['grp.unknown'] = @{ en = '{0} values this drive does not report: {1}'; ar = 'قيم مبلّغش عنها على القرص ده: {0}. وهي: {1}' }
$script:Str['grp.unknown1'] = @{ en = 'One value this drive does not report: {0}'; ar = 'قيمة واحدة القرص ده مابيبلّغش عنها: {0}' }
$script:Str['cd.hoursUse'] = @{ en = '{0} hours, about {1} years of use'; ar = '{0} ساعة، يعني حوالي {1} سنة استخدام' }
$script:Str['cd.hoursOne'] = @{ en = '{0} hours of use'; ar = '{0} ساعة استخدام' }
$script:Str['cd.techCopy'] = @{ en = 'Copy the technical details'; ar = 'انسخ التفاصيل التقنية' }
$script:Str['cd.techCopied'] = @{ en = 'The technical details are on the clipboard.'; ar = 'التفاصيل التقنية بقت على الكليبورد.' }

$script:Str['status.updateApplying'] = @{ en = 'Version {0} is downloaded and matches its checksum. Updating now; the window opens again in a moment.'; ar = 'نسخة {0} اتنزّلت وطبقت الـchecksum بتاعها. بيحدّث نفسه دلوقتي، والنافذة هتفتح تاني بعد لحظة.' }
$script:Str['status.updateNoWrite'] = @{ en = 'The folder the tool runs from cannot be written to, so the update was not applied. Nothing was changed.'; ar = 'الفولدر اللي الأداة شغالة منه مش قابل للكتابة، فالتحديث ماتطبقش. مفيش أي حاجة اتغيرت.' }
$script:Str['status.updateFailed'] = @{ en = 'The update could not be applied. Nothing was changed.'; ar = 'التحديث ماتطبقش. مفيش أي حاجة اتغيرت.' }
$script:Str['dlg.update.apply.title'] = @{ en = 'Install the new version?'; ar = 'تثبّت النسخة الجديدة؟' }
$script:Str['dlg.update.apply.body'] = @{ en = 'Version {0} has been downloaded and its checksum matches. Install it now? PC Care will close and open again.'; ar = 'نسخة {0} اتنزّلت والـchecksum بتاعها مطابق. تثبّتها دلوقتي؟ PC Care هيقفل ويفتح تاني.' }
$script:Str['status.updateReady'] = @{ en = 'Version {0} is downloaded and checked. Nothing was changed. Press Download update again when you want it installed.'; ar = 'نسخة {0} اتنزّلت واتأكدنا منها. مفيش أي حاجة اتغيرت. دوس «نزّل التحديث» تاني لما تحب تثبّتها.' }
$script:Str['status.updateStaged'] = @{ en = 'Version {0} is ready. It is applied the next time the tool starts.'; ar = 'نسخة {0} جاهزة، وهتتطبق أول ما الأداة تفتح تاني.' }

$script:Str['cd.unknownValue'] = @{ en = 'the drive did not report this one'; ar = 'القرص مابلّغش عن دي' }
$script:Str['cd.dataRead'] = @{ en = 'Data read'; ar = 'البيانات المقروءة' }
$script:Str['cd.dataWritten'] = @{ en = 'Data written'; ar = 'البيانات المكتوبة' }
$script:Str['cd.dataUnit'] = @{ en = 'from the drive counter itself, converted from 512-byte units'; ar = 'من عدّاد القرص نفسه، محوّلة من وحداته' }
$script:Str['cd.noBattery'] = @{ en = 'No battery on this PC.'; ar = 'مفيش بطارية على الكمبيوتر ده.' }
$script:Str['cd.battGood'] = @{ en = 'Holds its original capacity.'; ar = 'بتحافظ على سعتها الأصلية.' }
$script:Str['cd.battWatch'] = @{ en = 'Has lost part of its capacity.'; ar = 'نقصت شوية من سعتها.' }
$script:Str['cd.battBad'] = @{ en = 'Less than 60% of the original capacity.'; ar = 'أقل من 60% من السعة الأصلية.' }
$script:Str['cd.memNote'] = @{ en = 'Reading the modules is not a memory test.'; ar = 'قراءة الشرائح مش اختبار للرام.' }
$script:Str['cd.frzNone'] = @{ en = 'Nothing recorded in the last {0} days.'; ar = 'مفيش حاجة اتسجلت في آخر {0} يوم.' }
$script:Str['cd.errNone'] = @{ en = 'Nothing recorded in the last {0} days.'; ar = 'مفيش حاجة اتسجلت في آخر {0} أيام.' }
$script:Str['errp.dcom10'] = @{ en = 'A program asked Windows for something and it took too long'; ar = 'برنامج طلب حاجة من ويندوز وخد وقت أطول من اللازم' }
$script:Str['errp.svc'] = @{ en = 'A Windows service did not start'; ar = 'خدمة في ويندوز ماشتغلتش' }
$script:Str['errp.dcomPerm'] = @{ en = 'A program asked Windows for permission and did not get it'; ar = 'برنامج طلب صلاحية من ويندوز ومخدهاش' }
$script:Str['errp.dcomStart'] = @{ en = 'A program tried to start a Windows component and it did not start'; ar = 'برنامج حاول يشغّل مكوّن في ويندوز وماشتغلش' }

$script:Str['errp.log'] = @{ en = 'The event log itself reported a problem'; ar = 'لوج الأحداث نفسه بلّغ عن مشكلة' }
$script:Str['errp.generic'] = @{ en = 'Windows recorded a problem'; ar = 'ويندوز سجّل مشكلة' }
$script:Str['cd.errCountLine'] = @{ en = 'Times: {0}, last {1}'; ar = 'عدد المرات: {0}، آخرها {1}' }
$script:Str['cd.errTop'] = @{ en = 'Most often: {0}.'; ar = 'أكتر حاجة: {0}.' }

$script:Str['cd.topLine'] = @{ en = 'Most often: {0} {1}. Times: {2}.'; ar = 'أكتر حاجة متكررة: {0} {1}. عدد المرات: {2}.' }
$script:Str['cd.maintNever'] = @{ en = 'System file check and cleanup have not been run.'; ar = 'فحص ملفات النظام والتنظيف ماتشغلوش.' }
$script:Str['cd.detailsSource'] = @{ en = 'Source: {0}'; ar = 'المصدر: {0}' }
$script:Str['cd.srcLog'] = @{ en = 'System event log'; ar = 'سجل أحداث النظام' }
$script:Str['cd.srcMemory'] = @{ en = 'memory module data'; ar = 'بيانات شرائح الرام' }
$script:Str['cd.srcBattery'] = @{ en = 'battery report'; ar = 'تقرير البطارية' }
$script:Str['cd.srcStorage'] = @{ en = 'Windows storage counters'; ar = 'عدّادات التخزين في ويندوز' }
$script:Str['cd.gb'] = @{ en = 'GB'; ar = 'جيجا' }
$script:Str['cd.gbh'] = @{ en = 'GB'; ar = 'جيجا' }
$script:Str['cd.mwh'] = @{ en = 'mWh'; ar = 'مللي واط/ساعة' }
$script:Str['cd.celsius'] = @{ en = '°C'; ar = '°C' }
$script:Str['cd.pct'] = @{ en = '%'; ar = '%' }
$script:Str['cd.count'] = @{ en = '{0}'; ar = '{0}' }

# ---- Windows Update repair strings ----
$script:Str['wu.title'] = @{ en = 'Windows Update'; ar = 'إصلاح Windows Update' }
$script:Str['wu.note'] = @{ en = 'Stops the update services, moves the download cache and the update database aside, then starts the services again. Nothing is deleted: the old folders are kept with a date, and Put them back restores them.'; ar = 'بيوقف خدمات التحديث، وبينقل كاش التحميل وقاعدة بيانات التحديث جانباً، وبعدها يشغّل الخدمات تاني. مفيش أي حاجة بتتمسح: الفولدرات القديمة بتتحفظ بتاريخ، وزرار رجّعهم بيرجّعها.' }
$script:Str['wu.repair'] = @{ en = 'Repair Windows Update'; ar = 'صلّح Windows Update' }
$script:Str['wu.undo'] = @{ en = 'Put them back'; ar = 'رجّعهم' }
$script:Str['wu.confirm'] = @{ en = 'This stops the Windows Update services for a minute, moves two folders aside and starts the services again.`r`n`r`nNothing is deleted, and no registry key is changed. Continue?'; ar = 'ده بيوقف خدمات Windows Update لدقيقة، وينقل فولدرين جانباً، ويشغّل الخدمات تاني.`r`n`r`nمفيش أي حاجة بتتمسح، ومفيش أي مفتاح ريجستري بيتعدل. أكمل؟' }
$script:Str['wu.confirmUndo'] = @{ en = 'Put the folders back where they were?`r`n`r`nThe current ones are moved aside with a date, so this is reversible too.'; ar = 'أرجّع الفولدرات لمكانها؟`r`n`r`nاللي موجودين دلوقتي بيتنقلوا جانباً بتاريخ، فالخطوة دي قابلة للرجوع كمان.' }
$script:Str['wu.done'] = @{ en = 'Done. The services were started again.'; ar = 'خلص. الخدمات اتشغلت تاني.' }
$script:Str['wu.failed'] = @{ en = 'One step did not finish. The lines below say which.'; ar = 'خطوة مكملتش. السطور اللي تحت بتقول أنها.' }
$script:Str['wu.noFolders'] = @{ en = 'Nothing to move: Windows Update is already clean.'; ar = 'مفيش حاجة تتنقل: Windows Update نضيف خلاص.' }
$script:Str['wu.service'] = @{ en = 'service {0}: {1}'; ar = 'الخدمة {0}: {1}' }
$script:Str['wu.folder'] = @{ en = '{0} -> {1}'; ar = '{0} -> {1}' }
$script:Str['wu.folderMissing'] = @{ en = '{0} is not there'; ar = '{0} مش موجود' }
$script:Str['wu.undoDone'] = @{ en = 'The old folders are back in place.'; ar = 'الفولدرات القديمة رجعت مكانها.' }
$script:Str['wu.undoNone'] = @{ en = 'There is no saved folder to put back.'; ar = 'مفيش فولدر محفوظ يترجع.' }
$script:Str['wu.registryNote'] = @{ en = 'No registry key is touched by this. The component re-registration that some guides do is left out on purpose.'; ar = 'مفيش أي مفتاح ريجستري بيتلمس هنا. إعادة تسجيل المكوّنات اللي بعض الشروحات بتعملها متسابة برة عن قصد.' }

# ---- maintenance strings ----
$script:Str['mnt.title'] = @{ en = 'Maintenance'; ar = 'الصيانة' }
$script:Str['mnt.files'] = @{ en = 'System files'; ar = 'ملفات النظام' }
$script:Str['mnt.filesNote'] = @{ en = 'Checks and repairs the Windows image and the system files. This can take 10 to 30 minutes and needs administrator rights.'; ar = 'بيفحص ويصلّح صورة ويندوز وملفات النظام. ممكن ياخد من 10 لـ30 دقيقة ومحتاج صلاحيات مسؤول.' }
$script:Str['mnt.repair'] = @{ en = 'Check and repair'; ar = 'افحص وصلّح' }
$script:Str['mnt.scanDisk'] = @{ en = 'Also scan the disk first (takes several more minutes)'; ar = 'افحص القرص كمان الأول (بياخد كام دقيقة زيادة)' }
$script:Str['mnt.temp'] = @{ en = 'Temporary files'; ar = 'الملفات المؤقتة' }
$script:Str['mnt.tempNote'] = @{ en = 'Shows what is there before anything is deleted. Files in use are skipped, and nothing outside this list is touched.'; ar = 'بيوريك الموجود قبل ما يتمسح أي حاجة. الملفات المستخدمة بتتخطى، ومفيش أي حاجة بره القايمة دي بتتلمس.' }
$script:Str['mnt.scanTemp'] = @{ en = 'Show what can go'; ar = 'وريّني إيه اللي ينفع يتمسح' }
$script:Str['mnt.clean'] = @{ en = 'Delete the ticked ones'; ar = 'امسح اللي متعلّم عليه' }
$script:Str['mnt.running'] = @{ en = 'Working. This can take a while; the lines below are live.'; ar = 'بيشتغل. ممكن ياخد وقت، والسطور اللي تحت بتتحدث لحظياً.' }
$script:Str['mnt.stop'] = @{ en = 'Stop'; ar = 'وقف' }
$script:Str['mnt.done'] = @{ en = 'Finished.'; ar = 'خلص.' }
$script:Str['mnt.stopped'] = @{ en = 'Stopped. Nothing else was run.'; ar = 'اتوقف. مفيش حاجة تانية اتشغلت.' }
$script:Str['mnt.nothingTicked'] = @{ en = 'Tick at least one item first.'; ar = 'علّم على حاجة واحدة على الأقل الأول.' }
$script:Str['mnt.confirmClean'] = @{ en = 'Delete {0} from these {1} places?`r`n`r`n{2}`r`nFiles that are in use are skipped. Nothing outside this list is touched.'; ar = 'أمسح {0} من {1} أماكن؟`r`n`r`n{2}`r`nالملفات المستخدمة بتتخطى. مفيش أي حاجة بره القايمة دي بتتلمس.' }
$script:Str['mnt.confirmRepair'] = @{ en = 'This checks the Windows image and the system files, and repairs what it finds. It needs administrator rights and can take 10 to 30 minutes.`r`n`r`nNothing is deleted and no driver is touched. Continue?'; ar = 'ده بيفحص صورة ويندوز وملفات النظام ويصلّح اللي يلاقيه. محتاج صلاحيات مسؤول وممكن ياخد من 10 لـ30 دقيقة.`r`n`r`nمفيش أي حاجة بتتمسح ومفيش درايفر بيتلمس. أكمل؟' }
$script:Str['mnt.elevate'] = @{ en = 'This needs administrator rights. Windows will ask for permission.'; ar = 'ده محتاج صلاحيات مسؤول. ويندوز هيسألك على الإذن.' }
$script:Str['mnt.refused'] = @{ en = 'The administrator prompt was refused, so nothing ran.'; ar = 'طلب الصلاحية اترفض، فمفيش أي حاجة اشتغلت.' }
$script:Str['mnt.empty'] = @{ en = 'Nothing to delete here.'; ar = 'مفيش حاجة تتمسح هنا.' }
$script:Str['mnt.freed'] = @{ en = 'Deleted {0}, freed {1}. Files left because they were in use: {2}.'; ar = 'اتمسح {0}، واتحرر {1}. ملفات اتسابت لأنها كانت مستخدمة: {2}.' }
$script:Str['mnt.stepOk'] = @{ en = 'done'; ar = 'خلص' }
$script:Str['mnt.stepFailed'] = @{ en = 'failed'; ar = 'فشل' }
$script:Str['mnt.stepSkipped'] = @{ en = 'skipped'; ar = 'اتخطى' }
$script:Str['mnt.disk'] = @{ en = 'Disk scan'; ar = 'فحص القرص' }
$script:Str['mnt.dism'] = @{ en = 'Windows image (DISM)'; ar = 'صورة ويندوز (DISM)' }
$script:Str['mnt.sfc'] = @{ en = 'System files (SFC)'; ar = 'ملفات النظام (SFC)' }
$script:Str['mnt.cantStart'] = @{ en = 'The maintenance task did not start.'; ar = 'مهمة الصيانة مابدأتش.' }
$script:Str['mnt.reportTitle'] = @{ en = 'Maintenance'; ar = 'الصيانة' }
$script:Str['mnt.reportNone'] = @{ en = 'No maintenance was run in this session.'; ar = 'مفيش صيانة اشتغلت في الجلسة دي.' }
$script:Str['mnt.colStep'] = @{ en = 'Step'; ar = 'الخطوة' }
$script:Str['mnt.colName'] = @{ en = 'Name'; ar = 'الاسم' }
$script:Str['mnt.colCode'] = @{ en = 'Exit code'; ar = 'كود الخروج' }
$script:Str['mnt.colMeaning'] = @{ en = 'What it means'; ar = 'معناه إيه' }
$script:Str['mnt.colResult'] = @{ en = 'Result'; ar = 'النتيجة' }
$script:Str['mnt.colItem'] = @{ en = 'Place'; ar = 'المكان' }
$script:Str['mnt.colSize'] = @{ en = 'Size'; ar = 'الحجم' }
$script:Str['mnt.colFiles'] = @{ en = 'Files'; ar = 'الملفات' }
$script:Str['mnt.cleanupTitle'] = @{ en = 'Temporary files deleted'; ar = 'ملفات مؤقتة اتمسحت' }
$script:Str['mnt.freedLine'] = @{ en = 'Files deleted: {0}. Freed: {1}. Files left because they were in use: {2}.'; ar = 'ملفات اتمسحت: {0}. اتحرر: {1}. ملفات اتسابت لأنها كانت مستخدمة: {2}.' }
$script:Str['mnt.sizeOf'] = @{ en = 'Files: {0}, {1}'; ar = 'ملفات: {0}، {1}' }
$script:Str['mnt.none'] = @{ en = 'not there on this PC'; ar = 'مش موجود على الكمبيوتر ده' }
$script:Str['code.chkdsk.0'] = @{ en = 'No problems found.'; ar = 'مفيش مشاكل.' }
$script:Str['code.chkdsk.1'] = @{ en = 'Problems were found and fixed.'; ar = 'فيه مشاكل اتلقت واتصلحت.' }
$script:Str['code.chkdsk.2'] = @{ en = 'Cleanup was performed.'; ar = 'اتعمل تنظيف.' }
$script:Str['code.chkdsk.3'] = @{ en = 'The disk could not be checked.'; ar = 'القرص ماعرفش يتفحص.' }
$script:Str['code.dism.0'] = @{ en = 'The image is healthy, or was repaired.'; ar = 'الصورة سليمة، أو اتصلحت.' }
$script:Str['code.dism.3010'] = @{ en = 'Repaired. A restart is needed to finish.'; ar = 'اتصلحت. محتاج ريستارت عشان تكمل.' }
$script:Str['code.dism.other'] = @{ en = 'DISM reported a problem. The code above is the exact one.'; ar = 'DISM قال فيه مشكلة. الكود اللي فوق هو بالظبط.' }
$script:Str['code.sfc.0'] = @{ en = 'No integrity violations found.'; ar = 'مفيش أي تلف في ملفات النظام.' }
$script:Str['code.sfc.1'] = @{ en = 'Violations were found and repaired.'; ar = 'فيه تلف اتلقى واتصلح.' }
$script:Str['code.sfc.2'] = @{ en = 'SFC could not run.'; ar = 'SFC ماعرفش يشتغل.' }
$script:Str['code.sfc.3'] = @{ en = 'Some files could not be repaired. The details are in CBS.log.'; ar = 'فيه ملفات ماعرفتش تتصلح. التفاصيل في CBS.log.' }
$script:Str['code.sfc.other'] = @{ en = 'SFC finished with this code. The details are in CBS.log.'; ar = 'SFC خلص بالكود ده. التفاصيل في CBS.log.' }
$script:Str['temp.user'] = @{ en = 'Your temporary folder'; ar = 'فولدر الملفات المؤقتة بتاعك' }
$script:Str['temp.windows'] = @{ en = 'Windows temporary folder'; ar = 'فولدر ويندوز المؤقت' }
$script:Str['temp.wu'] = @{ en = 'Windows Update downloads (already installed)'; ar = 'تحميلات Windows Update (المثبتة خلاص)' }
$script:Str['temp.prefetch'] = @{ en = 'Prefetch (Windows rebuilds it)'; ar = 'Prefetch (ويندوز بيعيد بناءه)' }
$script:Str['temp.do'] = @{ en = 'Delivery Optimization cache'; ar = 'كاش Delivery Optimization' }

$script:BugChecks = @{
    [int64]278 = @{ name = 'VIDEO_TDR_FAILURE'; en = 'The graphics driver stopped responding and Windows could not recover it. Usually a graphics driver or a card that is overheating.'; ar = 'درايفر كارت الشاشة بطل يستجيب وويندوز ماعرفش يرجّعه. غالباً درايفر كارت الشاشة أو الكارت بيسخن.' }
    [int64]307 = @{ name = 'DPC_WATCHDOG_VIOLATION'; en = 'A driver held the machine for too long inside a deferred call. A driver problem, often storage or network.'; ar = 'درايفر مسك الجهاز وقت أطول من المسموح. مشكلة درايفر، غالباً تخزين أو شبكة.' }
    [int64]159 = @{ name = 'DRIVER_POWER_STATE_FAILURE'; en = 'A driver did not go to sleep or wake up correctly. It shows up when the PC sleeps, resumes or shuts down.'; ar = 'درايفر ماعرفش ينام أو يصحى صح. بيظهر وقت النوم أو الاستيقاظ أو الإغلاق.' }
    [int64]209 = @{ name = 'DRIVER_IRQL_NOT_LESS_OR_EQUAL'; en = 'A driver touched memory it should not have touched.'; ar = 'درايفر لمس ذاكرة مش من حقه يلمسها.' }
    [int64]10 = @{ name = 'IRQL_NOT_LESS_OR_EQUAL'; en = 'A driver touched memory it should not have touched.'; ar = 'درايفر لمس ذاكرة مش من حقه يلمسها.' }
    [int64]30 = @{ name = 'KMODE_EXCEPTION_NOT_HANDLED'; en = 'A driver or Windows component hit an error it did not handle.'; ar = 'درايفر أو مكوّن ويندوز قابل خطأ وماعالجوش.' }
    [int64]80 = @{ name = 'PAGE_FAULT_IN_NONPAGED_AREA'; en = 'Windows asked for memory that was not there. Often a driver, sometimes failing memory.'; ar = 'ويندوز طلب ذاكرة مش موجودة. غالباً درايفر، وساعات رام بايظة.' }
    [int64]126 = @{ name = 'SYSTEM_THREAD_EXCEPTION_NOT_HANDLED'; en = 'A Windows component or driver hit an error it did not handle.'; ar = 'مكوّن ويندوز أو درايفر قابل خطأ وماعالجوش.' }
    [int64]292 = @{ name = 'WHEA_UNCORRECTABLE_ERROR'; en = 'The hardware itself reported an error it could not correct: the CPU, the memory or the board.'; ar = 'العتاد نفسه بلّغ عن خطأ ماعرفش يصلحه: المعالج أو الرام أو البوردة.' }
    [int64]281 = @{ name = 'VIDEO_SCHEDULER_INTERNAL_ERROR'; en = 'The graphics scheduler failed. A graphics driver problem.'; ar = 'جدولة كارت الشاشة فشلت. مشكلة في درايفر كارت الشاشة.' }
    [int64]59 = @{ name = 'SYSTEM_SERVICE_EXCEPTION'; en = 'A routine in a driver or Windows failed while doing a system call.'; ar = 'روتين في درايفر أو ويندوز فشل وهو بينفذ نداء نظام.' }
    [int64]239 = @{ name = 'CRITICAL_PROCESS_DIED'; en = 'A process Windows cannot live without stopped. Often storage or a driver behind it.'; ar = 'عملية ويندوز ماعرفش يعيش من غيرها وقفت. غالباً تخزين أو درايفر وراها.' }
    [int64]26 = @{ name = 'MEMORY_MANAGEMENT'; en = 'Windows found its memory management broken. Often failing memory or a driver.'; ar = 'ويندوز لقى إدارة الذاكرة بايظة. غالباً رام بايظة أو درايفر.' }
    [int64]313 = @{ name = 'KERNEL_SECURITY_CHECK_FAILURE'; en = 'A Windows structure was corrupted. Often a driver.'; ar = 'بنية في ويندوز اتخربت. غالباً درايفر.' }
    [int64]340 = @{ name = 'UNEXPECTED_STORE_EXCEPTION'; en = 'The memory store failed, which usually means the drive or its driver.'; ar = 'مخزن الذاكرة فشل، وده غالباً معناه القرص أو درايفره.' }
}

# ---- value status + freeze records ----
$script:Str['st.available'] = @{ en = 'available'; ar = 'متاح' }
$script:Str['st.unsupported'] = @{ en = 'not supported'; ar = 'مش مدعوم' }
$script:Str['st.unavailable'] = @{ en = 'unavailable'; ar = 'مش متاح' }
$script:Str['st.permission'] = @{ en = 'permission required'; ar = 'محتاج صلاحية' }
$script:Str['st.error'] = @{ en = 'error'; ar = 'خطأ' }
$script:Str['st.sourceLine'] = @{ en = 'Source: {0} · {1}'; ar = 'المصدر: {0} · {1}' }
$script:Str['st.noValue'] = @{ en = 'Windows did not report this value'; ar = 'ويندوز مابلّغش عن القيمة دي' }
$script:Str['frz.title'] = @{ en = 'Freezes and crashes'; ar = 'التهنيج والكراش' }
$script:Str['frz.none'] = @{ en = 'Windows recorded no freeze or crash in the last {0} days.'; ar = 'ويندوز مسجلش أي تهنيج أو كراش في آخر {0} يوم.' }
$script:Str['frz.count'] = @{ en = 'Freeze and crash records in the last {1} days: {0}. Each one is one moment Windows stopped or recovered.'; ar = 'حوادث في آخر {1} يوم: {0}. كل واحدة لحظة ويندوز وقف فيها أو رجع لوحده.' }
$script:Str['frz.cause.bugcheck'] = @{ en = 'The PC crashed with stop code {0} ({1}).'; ar = 'الكمبيوتر كراش بكود {0} ({1}).' }
$script:Str['frz.cause.tdr'] = @{ en = 'The graphics driver stopped responding and Windows recovered it.'; ar = 'درايفر كارت الشاشة بطل يستجيب وويندوز رجّعه لوحده.' }
$script:Str['frz.cause.tdrpower'] = @{ en = 'The graphics driver stopped responding, and then the PC stopped without writing a crash dump.'; ar = 'درايفر كارت الشاشة بطل يستجيب، وبعدها الكمبيوتر وقف من غير ما يكتب crash dump.' }
$script:Str['frz.cause.disk'] = @{ en = 'A disk stopped responding.'; ar = 'قرص بطل يستجيب.' }
$script:Str['frz.cause.whea'] = @{ en = 'A hardware error was reported by the machine check.'; ar = 'فيه خطأ عتاد اتسجل من الـmachine check.' }
$script:Str['frz.cause.apphang'] = @{ en = '{0} stopped responding.'; ar = '{0} بطل يستجيب.' }
$script:Str['frz.cause.power'] = @{ en = 'The PC stopped without writing a crash dump: power loss or a hard hang.'; ar = 'الكمبيوتر وقف من غير ما يكتب crash dump: قطع كهرباء أو تهنيج كامل.' }
$script:Str['frz.cause.unexpected'] = @{ en = 'The PC went off on its own: no crash dump, so Windows could not record what happened. Power loss, a hard reset, or the battery cut out.'; ar = 'الكمبيوتر قفل لوحده: مفيش crash dump، فويندوز مالوش سجل بآخر لحظة. يا قطع كهرباء يا ريستارت بالإيد يا البطارية قطعت.' }
$script:Str['frz.unexpectedLine'] = @{ en = 'Unexpected shutdowns with no crash record: {0}. The PC went off on its own.'; ar = 'قفلات من غير سابق إنذار ومن غير crash record: {0}. الكمبيوتر قفل لوحده.' }
$script:Str['frz.unexpected1'] = @{ en = 'One unexpected shutdown with no crash record: the PC went off on its own.'; ar = 'قفلة واحدة من غير سابق إنذار ومن غير crash record: الكمبيوتر قفل لوحده.' }
$script:Str['frz.offBattery'] = @{ en = 'The last time it went off it was on the battery at {0}%, so the battery running out is the likely cause.'; ar = 'آخر مرة قفل كان على البطارية عند {0}%، فالسبب الأرجح إن البطارية خلصت.' }
$script:Str['frz.offAc'] = @{ en = 'The last time it went off it was on the charger, so a flat battery is not the cause.'; ar = 'آخر مرة قفل كان على الشاحن، فالبطارية مش هي السبب.' }
$script:Str['frz.offBatteryDetail'] = @{ en = 'Battery report, {0}: on battery, {1}% remaining.'; ar = 'تقرير البطارية، {0}: على البطارية، فاضل {1}%.' }
$script:Str['frz.offAcDetail'] = @{ en = 'Battery report, {0}: on the charger.'; ar = 'تقرير البطارية، {0}: على الشاحن.' }
$script:Str['frz.unexpected2'] = @{ en = 'Two unexpected shutdowns with no crash record: the PC went off on its own twice.'; ar = 'قفلتين من غير سابق إنذار ومن غير crash record: الكمبيوتر قفل لوحده مرتين.' }
$script:Str['frz.cause.unknown'] = @{ en = 'Windows recorded the stop, but nothing in the log points at a cause.'; ar = 'ويندوز سجل الوقفة، بس مفيش حاجة في اللوج بتشاور على سبب.' }
$script:Str['frz.when'] = @{ en = 'When'; ar = 'امتى' }
$script:Str['frz.what'] = @{ en = 'What Windows recorded'; ar = 'ويندوز سجل إيه' }
$script:Str['frz.points'] = @{ en = 'What it points to'; ar = 'بيشاور على إيه' }
$script:Str['frz.evidence'] = @{ en = 'Evidence'; ar = 'الدليل' }
$script:Str['frz.source'] = @{ en = 'Source: System log, each event checked by the part of Windows that wrote it, last {0} days.'; ar = 'المصدر: لوج النظام، وكل حدث متأكد من الجزء اللي كتبه في ويندوز، آخر {0} يوم.' }
$script:Str['frz.ev'] = @{ en = 'Event {0} from {1}'; ar = 'حدث {0} من {1}' }
$script:Str['frz.noDump'] = @{ en = 'no crash dump was written'; ar = 'مفيش crash dump اتكتب' }
$script:Str['frz.tdrDriver'] = @{ en = 'driver {0}'; ar = 'الدرايفر {0}' }
$script:Str['admin.button'] = @{ en = 'Run as administrator'; ar = 'شغّلها كمسؤول' }
$script:Str['admin.note'] = @{ en = 'Some values need administrator rights. Windows will ask for permission.'; ar = 'فيه قيم محتاجة صلاحيات مسؤول. ويندوز هيسألك على الإذن.' }
$script:Str['admin.refused'] = @{ en = 'The administrator prompt was refused, so the check ran without those values.'; ar = 'طلب الصلاحية اترفض، فالفحص اشتغل من غير القيم دي.' }
$script:Str['admin.done'] = @{ en = 'Ran with administrator rights.'; ar = 'اشتغلت بصلاحيات مسؤول.' }
$script:Str['admin.failed'] = @{ en = 'The elevated run did not start.'; ar = 'التشغيل بصلاحيات مسؤول مابدأش.' }
$script:Str['frz.section'] = @{ en = '== {0} (last {1} days) =='; ar = '== {0} (آخر {1} يوم) ==' }
$script:Str['frz.summaryLine'] = @{ en = 'Records: {0}.'; ar = 'حوادث: {0}.' }

# ---- backup note strings ----
$script:Str['note.title'] = @{ en = 'PC Care {0} - backup of the drivers on this PC'; ar = 'PC Care {0} - نسخة احتياطية من درايفرات الكمبيوتر ده' }
$script:Str['note.machine'] = @{ en = 'Machine        : {0}'; ar = 'الجهاز         : {0}' }
$script:Str['note.taken'] = @{ en = 'Taken          : {0}'; ar = 'وقت النسخ      : {0}' }
$script:Str['note.method'] = @{ en = 'Copied with    : {0}'; ar = 'اتنسخت بـ      : {0}' }
$script:Str['note.packages'] = @{ en = 'Driver packages: {0}'; ar = 'عدد الدرايفرات : {0}' }
$script:Str['note.folder'] = @{ en = 'Folder         : {0}'; ar = 'الفولدر        : {0}' }
$script:Str['note.restore'] = @{ en = 'Restore point  : {0}'; ar = 'نقطة الاستعادة : {0}' }
$script:Str['note.what1'] = @{ en = 'This folder holds the driver packages Windows already had installed, copied out by Windows itself. Nothing was downloaded from the internet.'; ar = 'الفولدر ده فيه نسخة من درايفرات الويندوز اللي كانت متثبتة، ونسخها ويندوز نفسه. مفيش أي حاجة اتحمّلت من النت.' }
$script:Str['note.head'] = @{ en = '--- How to put an old driver back ---'; ar = '--- إزاي ترجّع درايفر قديم ---' }
$script:Str['note.s1'] = @{ en = '1. Device Manager -> right-click the device -> Properties -> Driver -> Roll back driver. This works while Windows still keeps the previous driver, which is usually right after an update.'; ar = '1. Device Manager -> رايت كليك على الجهاز -> Properties -> Driver -> Roll back driver. ده بيشتغل طول ما ويندوز لسه محتفظ بالدرايفر القديم، وده غالباً بعد التحديث على طول.' }
$script:Str['note.s2'] = @{ en = '2. If that button is greyed out: Device Manager -> right-click the device -> Update driver -> Browse my computer -> pick this folder (tick Include subfolders) -> Next.'; ar = '2. لو الزرار مش متاح: Device Manager -> رايت كليك على الجهاز -> Update driver -> Browse my computer -> اختار الفولدر ده (علّم على Include subfolders) -> Next.' }
$script:Str['note.s3'] = @{ en = '3. If the PC itself misbehaves: Start -> "Create a restore point" -> System Restore -> choose the point named "PC Care".'; ar = '3. لو الجهاز نفسه بايظ: Start -> "Create a restore point" -> System Restore -> اختار النقطة اللي اسمها "PC Care".' }
$script:Str['note.s4'] = @{ en = '4. If the screen or the network stops working: hold Shift while you click Restart to get into Safe Mode, then do step 1 or 2 there.'; ar = '4. لو الشاشة أو الشبكة وقعت: دوس Restart وانت ماسك Shift عشان تدخل Safe Mode، وبعدها اعمل خطوة 1 أو 2 هناك.' }
$script:Str['bk.notAttempted'] = @{ en = 'not attempted'; ar = 'ماتجربتش' }
$script:Str['rp.title'] = @{ en = 'Run the repair without a restore point?'; ar = 'أشغّل الإصلاح من غير نقطة استعادة؟' }
$script:Str['rp.continueAnyway'] = @{ en = 'A restore point is the way back from this repair. Without one there is no way back from here. Run it anyway?'; ar = 'نقطة الاستعادة هي طريق الرجوع من الإصلاح ده. من غيرها مفيش رجوع من هنا. أشغّله برضه؟' }
$script:Str['rp.declined'] = @{ en = 'Nothing was run: no restore point was made, and you chose not to go on without one.'; ar = 'مفيش حاجة اشتغلت: مفيش نقطة استعادة اتعملت، واخترت ماتكملش من غيرها.' }
$script:Str['bk.sysProtOff'] = @{ en = 'System Protection is turned off on this PC, so no restore point was made.'; ar = 'حماية النظام مقفولة على الكمبيوتر ده، فمفيش نقطة استعادة اتعملت.' }
$script:Str['bk.failed'] = @{ en = 'Windows did not make a restore point: {0}'; ar = 'ويندوز ماعملش نقطة استعادة: {0}' }
$script:Str['bk.created'] = @{ en = 'Restore point created.'; ar = 'نقطة الاستعادة اتعملت.' }
$script:Str['bk.noPoint'] = @{ en = 'Windows accepted the request but added no restore point. Windows normally allows one restore point every 24 hours, and System Protection may be off. The driver files are still backed up.'; ar = 'ويندوز قبل الطلب بس ماضافش نقطة استعادة. ويندوز عادةً بيسمح بنقطة واحدة كل 24 ساعة، وممكن حماية النظام تكون مقفولة. ملفات الدرايفرات متنسخة برضه.' }
$script:Str['bk.notAttemptedReason'] = @{ en = 'Restore point not attempted: {0}'; ar = 'نقطة الاستعادة ماتجربتش: {0}' }

# ---- health check strings ----
$script:Str['diag.title'] = @{ en = 'Health check'; ar = 'فحص الصحة' }
$script:Str['diag.run'] = @{ en = 'Run the check'; ar = 'ابدأ الفحص' }
$script:Str['diag.working'] = @{ en = 'Reading the disks, the battery, the memory and the System log...'; ar = 'بيقرا الأقراص والبطارية والرام ولوج النظام...' }
$script:Str['diag.workingWhy'] = @{ en = 'The cards appear here as soon as the numbers are read. This usually takes a few seconds.'; ar = 'الكروت بتظهر هنا أول ما الأرقام تتقرا. عادةً بياخد كام ثانية.' }
$script:Str['diag.readOnly'] = @{ en = 'Everything here is read-only. Nothing is changed, deleted or installed.'; ar = 'كل اللي هنا قراءة بس. مفيش أي حاجة بتتغير أو بتتمسح أو بتتثبت.' }
$script:Str['diag.disks'] = @{ en = 'Disks'; ar = 'الأقراص' }
$script:Str['diag.battery'] = @{ en = 'Battery'; ar = 'البطارية' }
$script:Str['diag.memory'] = @{ en = 'Memory'; ar = 'الرام' }
$script:Str['diag.errors'] = @{ en = 'System errors, last 7 days'; ar = 'أخطاء النظام، آخر 7 أيام' }
$script:Str['diag.noDisks'] = @{ en = 'Windows did not report any disk on this PC.'; ar = 'ويندوز مابلّغش عن أي قرص على الكمبيوتر ده.' }
$script:Str['diag.diskLine'] = @{ en = '{0}   ·   {1}   ·   {2} GB'; ar = '{0}   ·   {1}   ·   {2} جيجا' }
$script:Str['diag.healthy'] = @{ en = 'Healthy'; ar = 'سليم' }
$script:Str['diag.warning'] = @{ en = 'Warning'; ar = 'تحذير' }
$script:Str['diag.unhealthy'] = @{ en = 'Unhealthy'; ar = 'تعبان' }
$script:Str['diag.health'] = @{ en = 'Health'; ar = 'الحالة' }
$script:Str['diag.temp'] = @{ en = 'Temperature'; ar = 'الحرارة' }
$script:Str['diag.wear'] = @{ en = 'Wear'; ar = 'نسبة الاستهلاك' }
$script:Str['diag.powerOn'] = @{ en = 'Power-on hours'; ar = 'ساعات التشغيل' }
$script:Str['diag.readErr'] = @{ en = 'Read errors'; ar = 'أخطاء قراءة' }
$script:Str['diag.writeErr'] = @{ en = 'Write errors'; ar = 'أخطاء كتابة' }
$script:Str['diag.verdict'] = @{ en = 'Verdict'; ar = 'الخلاصة' }
$script:Str['diag.v.ok'] = @{ en = 'OK'; ar = 'سليم' }
$script:Str['diag.v.watch'] = @{ en = 'Watch'; ar = 'خد بالك' }
$script:Str['diag.v.act'] = @{ en = 'Needs attention'; ar = 'محتاج تدخل' }
$script:Str['diag.v.okWhy'] = @{ en = 'Nothing here looks wrong.'; ar = 'مفيش حاجة باينة غلط.' }
$script:Str['diag.v.watchWhy'] = @{ en = 'The counters show wear or errors. Back up your files and plan a replacement.'; ar = 'العدادات بتقول فيه استهلاك أو أخطاء. خد نسخة من ملفاتك وفكّر في تغيير القرص.' }
$script:Str['diag.v.actWhy'] = @{ en = 'Windows itself reports this disk as unhealthy. Back up your files now.'; ar = 'ويندوز نفسه بيقول إن القرص ده تعبان. خد نسخة من ملفاتك دلوقتي.' }
$script:Str['diag.na'] = @{ en = 'not reported by Windows on this PC'; ar = 'ويندوز مابيبلغش عنها على الكمبيوتر ده' }
$script:Str['diag.noBattery'] = @{ en = 'This PC has no battery, or Windows does not report one.'; ar = 'الكمبيوتر ده مفيش فيه بطارية، أو ويندوز مابيبلغش عنها.' }
$script:Str['diag.design'] = @{ en = 'Design capacity'; ar = 'السعة الأصلية' }
$script:Str['diag.full'] = @{ en = 'Full charge capacity'; ar = 'السعة بالشحنة الكاملة' }
$script:Str['diag.battHealth'] = @{ en = 'Battery health'; ar = 'صحة البطارية' }
$script:Str['diag.cycles'] = @{ en = 'Charge cycles'; ar = 'عدد دورات الشحن' }
$script:Str['diag.charge'] = @{ en = 'Charge now'; ar = 'الشحن دلوقتي' }
$script:Str['diag.mWh'] = @{ en = '{0} mWh'; ar = '{0} مللي واط/ساعة' }
$script:Str['diag.pct'] = @{ en = '{0}%'; ar = '{0}%' }
$script:Str['diag.battGood'] = @{ en = 'The battery still holds most of its original capacity.'; ar = 'البطارية لسه شايلة معظم سعتها الأصلية.' }
$script:Str['diag.battWatch'] = @{ en = 'The battery has lost a noticeable part of its capacity.'; ar = 'البطارية فقدت جزء ملحوظ من سعتها.' }
$script:Str['diag.battBad'] = @{ en = 'The battery holds less than 60% of its original capacity. A replacement is worth it.'; ar = 'البطارية شايلة أقل من 60% من سعتها الأصلية. تستاهل تتغير.' }
$script:Str['diag.memTotal'] = @{ en = 'Total memory: {0} GB. Modules: {1}. Slots: {2}.'; ar = 'إجمالي الرام: {0} جيجا. الشرائح: {1}. السلوتات: {2}.' }
$script:Str['diag.memModule'] = @{ en = '{0}: {1} GB, {2} MHz, {3} {4}'; ar = '{0}: {1} جيجا، {2} ميجاهرتز، {3} {4}' }
$script:Str['diag.memNote'] = @{ en = 'Reading the modules is not a memory test. If Windows reports crashes, a memory test needs a restart: press Start, type Windows Memory Diagnostic, and let it run.'; ar = 'قراءة الشرائح مش اختبار للرام. لو ويندوز بيقول فيه كراشات، اختبار الرام محتاج ريستارت: دوس Start واكتب Windows Memory Diagnostic وسيبه يشتغل.' }
$script:Str['diag.errNone'] = @{ en = 'No critical or error events in the System log in the last 7 days.'; ar = 'مفيش أخطاء في لوج النظام في آخر 7 أيام.' }
$script:Str['diag.errCount'] = @{ en = 'Critical events: {0}. Error events: {1}. Last 7 days.'; ar = 'أخطاء جسيمة: {0}. أخطاء عادية: {1}. آخر 7 أيام.' }
$script:Str['diag.errGroup'] = @{ en = '{0}  (ID {1})  x{2}  last {3}'; ar = '{0}  (كود {1})  عدد {2}  آخر مرة {3}' }
$script:Str['diag.errNote41'] = @{ en = 'The PC shut down without warning: power loss or a hard reset.'; ar = 'الكمبيوتر قفل من غير سابق إنذار: قطع كهرباء أو ريستارت بالإيد.' }
$script:Str['diag.errNote6008'] = @{ en = 'Windows found that the previous shutdown was unexpected.'; ar = 'ويندوز لقى إن القفل اللي قبله كان غير متوقع.' }
$script:Str['diag.errNote7'] = @{ en = 'A disk has a bad block.'; ar = 'فيه بلوك تالف على قرص.' }
$script:Str['diag.errNote11'] = @{ en = 'A disk reported a controller error.'; ar = 'قرص بلّغ عن خطأ في الكونترولر.' }
$script:Str['diag.errNote51'] = @{ en = 'A write to the disk failed.'; ar = 'عملية كتابة على القرص فشلت.' }
$script:Str['diag.errNote153'] = @{ en = 'A disk request timed out and was retried.'; ar = 'طلب على القرص خد وقت زيادة واتعاد.' }
$script:Str['diag.errNote17'] = @{ en = 'A corrected hardware error was recorded.'; ar = 'خطأ عتاد اتصلّح واتسجل.' }
$script:Str['diag.errNote18'] = @{ en = 'A corrected hardware error happened.'; ar = 'حصل خطأ عتاد واتصلّح.' }
$script:Str['diag.errNote19'] = @{ en = 'An uncorrected hardware error happened.'; ar = 'حصل خطأ عتاد ماتصلحش.' }
$script:Str['diag.errNote1001'] = @{ en = 'Windows recorded a crash (bugcheck).'; ar = 'ويندوز سجل كراش.' }
$script:Str['diag.needAdmin'] = @{ en = 'Windows did not report the disk counters for this PC. Running PC Care as administrator usually lets Windows report them.'; ar = 'ويندوز مابلّغش عن عدادات الأقراص على الكمبيوتر ده. لو شغّلت الأداة كمسؤول (Run as administrator) ويندوز عادةً بيبلّغ عنها.' }
$script:Str['diag.notAvailable'] = @{ en = 'The check could not run.'; ar = 'الفحص ماعرفش يشتغل.' }
$script:Str['diag.failed'] = @{ en = 'The health check did not finish.'; ar = 'فحص الصحة ماكملش.' }
$script:Str['rep.healthTitle'] = @{ en = 'Health check'; ar = 'فحص الصحة' }
$script:Str['rep.batteryName'] = @{ en = 'Battery'; ar = 'البطارية' }
$script:Str['rep.colDisk'] = @{ en = 'Disk'; ar = 'القرص' }
$script:Str['rep.colTemp'] = @{ en = 'Temp (C)'; ar = 'الحرارة (C)' }
$script:Str['rep.colWear'] = @{ en = 'Wear'; ar = 'الاستهلاك' }
$script:Str['rep.colErrors'] = @{ en = 'Errors'; ar = 'الأخطاء' }
$script:Str['rep.colVerdict'] = @{ en = 'Verdict'; ar = 'الخلاصة' }
$script:Str['rep.healthNote'] = @{ en = 'These numbers come from Windows itself. They are a warning system, not a guarantee: a disk can fail while its counters still look fine, so keep backups.'; ar = 'الأرقام دي جاية من ويندوز نفسه. هي نظام تحذير مش ضمان: ممكن قرص يبوظ وعداداته لسه شايلة كويس، فخلي عندك نسخ احتياطية.' }

# ---- problem / plan / policy strings ----
$script:Str['fam.missing-driver'] = @{ en = 'Windows has no working driver bound to this device.'; ar = 'ويندوز مفيش عنده درايفر شغال مربوط بالجهاز ده.' }
$script:Str['fam.failed-start'] = @{ en = 'A driver is there but the device did not start with it.'; ar = 'فيه درايفر موجود بس الجهاز مابدأش بيه.' }
$script:Str['fam.disabled'] = @{ en = 'The device is turned off in Windows, so nothing is wrong with the driver itself.'; ar = 'الجهاز متقفل في ويندوز، فالدرايفر نفسه فيه مشكلة.' }
$script:Str['fam.blocked'] = @{ en = 'Windows is refusing the driver: signature or a block list, not a missing file.'; ar = 'ويندوز رافض الدرايفر: توقيع أو block list، مش ملف ناقص.' }
$script:Str['fam.reboot'] = @{ en = 'Windows needs a restart before this device can work.'; ar = 'ويندوز محتاج ريستارت قبل ما الجهاز ده يشتغل.' }
$script:Str['fam.resource'] = @{ en = 'The device cannot get the resources it needs (IRQ, memory, I/O).'; ar = 'الجهاز مش قادر ياخد الموارد اللي محتاجها (IRQ أو ذاكرة أو I/O).' }
$script:Str['fam.hardware'] = @{ en = 'Windows cannot see the hardware itself.'; ar = 'ويندوز مش شايف العتاد نفسه.' }
$script:Str['fam.none'] = @{ en = 'No problem recorded for this device.'; ar = 'مفيش مشكلة متسجلة للجهاز ده.' }
$script:Str['fam.unknown'] = @{ en = 'Windows reports a problem but the code does not say what kind.'; ar = 'ويندوز بيقول فيه مشكلة بس الكود مش بيقول نوعها.' }
$script:Str['act.missing-driver'] = @{ en = 'install a driver (Windows Update, or one already on this PC), then restart the device'; ar = 'تثبيت درايفر (من Windows Update أو واحد موجود على الكمبيوتر)، وبعدها ريستارت للجهاز' }
$script:Str['act.failed-start'] = @{ en = 'restart the device, then a different driver if that does not help'; ar = 'ريستارت للجهاز، ولو مافيش فايدة يبقى درايفر تاني' }
$script:Str['act.disabled'] = @{ en = 'turn the device back on'; ar = 'تشغيل الجهاز تاني' }
$script:Str['act.reboot'] = @{ en = 'a restart of the PC finishes it'; ar = 'ريستارت للكمبيوتر بيخلص الموضوع' }
$script:Str['act.hardware'] = @{ en = 'look for the hardware again'; ar = 'ندور على العتاد تاني' }
$script:Str['act.resource'] = @{ en = 'explain it: BIOS, firmware or a conflict, not a driver install'; ar = 'شرح بس: BIOS أو firmware أو تعارض، مش تثبيت درايفر' }
$script:Str['act.blocked'] = @{ en = 'explain it: signature or block list, not a missing file'; ar = 'شرح بس: توقيع أو block list، مش ملف ناقص' }
$script:Str['act.other'] = @{ en = 'restart the device once, then the official page'; ar = 'ريستارت للجهاز مرة، وبعدها الصفحة الرسمية' }
$script:Str['undo.none'] = @{ en = 'Nothing to undo: this program only knows about driver installs it made itself, and it has not made one yet.'; ar = 'مفيش حاجة أرجّعها: البرنامج ده مابيعرفش غير التثبيتات اللي عملها هو، ولسه ماعملش ولا واحد.' }
$script:Str['undo.missingFolder'] = @{ en = 'Cannot undo this: the backup it used is no longer at {0}.'; ar = 'مش قادر أرجّع ده: النسخة الاحتياطية اللي استخدمها مابقيتش موجودة في {0}.' }
$script:Str['undo.missingInf'] = @{ en = 'Cannot undo this: the package it needs ({0}) is not in the backup at {1}.'; ar = 'مش قادر أرجّع ده: الحزمة اللي محتاجها ({0}) مش موجودة في النسخة الاحتياطية في {1}.' }
$script:Str['undo.noInf'] = @{ en = 'Cannot undo this: the record of that install does not say which driver package was there before {0}.'; ar = 'مش قادر أرجّع ده: السجل بتاع التثبيت ده مابيقولش أنهي حزمة درايفر كانت قبل {0}.' }
$script:Str['undo.confirmTitle'] = @{ en = 'Undo the last driver install?'; ar = 'أرجّع آخر تثبيت درايفر؟' }
$script:Str['undo.confirmBody'] = @{ en = 'Put the driver that was on {0} back: version {1}.' + "`r`n`r`n" + 'The package is the one in the backup folder, at {2}.' + "`r`n`r`n" + 'PC Care will run Windows own pnputil on that file. No other device and no other file is touched. The PC may need a restart.'; ar = 'هرجّع الدرايفر اللي كان على {0}: إصدار {1}.' + "`r`n`r`n" + 'الحزمة هي اللي في فولدر النسخة الاحتياطية، في {2}.' + "`r`n`r`n" + 'PC Care هيشغّل pnputil بتاع ويندوز على الملف ده. مفيش جهاز تاني ولا ملف تاني هيتلمس. وممكن الكمبيوتر يحتاج ريستارت.' }
$script:Str['undo.running'] = @{ en = 'Putting the earlier driver back...'; ar = 'برجّع الدرايفر القديم…' }
$script:Str['undo.done'] = @{ en = 'The earlier driver is back on {0}: version {1}.'; ar = 'الدرايفر القديم رجع على {0}: إصدار {1}.' }
$script:Str['undo.notBack'] = @{ en = 'The undo ran but {0} is still on version {1}. Windows kept the newer driver; Device Manager can force the older one.'; ar = 'التراجع اشتغل بس {0} لسه على إصدار {1}. ويندوز خلا الدرايفر الأحدث؛ Device Manager يقدر يفرض الأقدم.' }
$script:Str['undo.failed'] = @{ en = 'The undo did not run: {0}'; ar = 'التراجع ماشتغلش: {0}' }
$script:Str['btn.undo'] = @{ en = 'Undo the last install'; ar = 'أرجّع آخر تثبيت' }
$script:Str['menu.undo'] = @{ en = 'Undo the last driver install'; ar = 'أرجّع آخر تثبيت درايفر' }
$script:Str['plan.offPurpose.label'] = @{ en = 'This device is off on purpose'; ar = 'الجهاز ده متوقف عن قصد' }
$script:Str['plan.offPurpose.why'] = @{ en = 'Windows says it is disabled. That is a choice, not a fault, so nothing here turns it back on. Use Device Manager if you want it enabled.'; ar = 'ويندوز بيقول إنه متوقف. ده اختيار مش عطل، فمفيش حاجة هنا بترجّعه شغّال. لو عايزه يشتغل استخدم Device Manager.' }
$script:Str['plan.notThere.label'] = @{ en = 'This device is not connected'; ar = 'الجهاز ده مش موصول' }
$script:Str['plan.notThere.why'] = @{ en = 'Windows cannot see it, so there is nothing on this PC to repair. Plug it in and press Scan for new devices.'; ar = 'ويندوز مش شايفه، فمفيش حاجة على الجهاز تتصلح. وصّله ودوس «افحص أجهزة جديدة».' }
$script:Str['plan.enable.label'] = @{ en = 'Turn this device back on'; ar = 'شغّل الجهاز ده تاني' }
$script:Str['plan.enable.why'] = @{ en = 'It is switched off in Windows, so turning it on is the whole fix.'; ar = 'متقفل في ويندوز، فتشتغيله هو الحل كله.' }
$script:Str['plan.restart.label'] = @{ en = 'Restart the device'; ar = 'ريستارت للجهاز' }
$script:Str['plan.restart.why'] = @{ en = 'This reloads the driver without touching anything else.'; ar = 'ده بيعيد تحميل الدرايفر من غير ما يلمس حاجة تانية.' }
$script:Str['plan.restart.why2'] = @{ en = 'If it still reports a problem after being turned on, restarting it reloads the driver.'; ar = 'لو لسه بيقول فيه مشكلة بعد التشغيل، الريستارت بيعيد تحميل الدرايفر.' }
$script:Str['plan.restart.why3'] = @{ en = 'A restart makes Windows pick the driver up again.'; ar = 'الريستارت بيخلي ويندوز يمسك الدرايفر تاني.' }
$script:Str['plan.restart.why4'] = @{ en = 'For a code the tool cannot place, restarting the device is the safest thing to try once.'; ar = 'لما الأداة ماتعرفش تصنّف الكود، ريستارت الجهاز هو أأمن حاجة تتجرب مرة.' }
$script:Str['plan.wu.label'] = @{ en = 'Install the Windows Update driver {0}'; ar = 'ثبّت درايفر Windows Update {0}' }
$script:Str['plan.wu.why'] = @{ en = 'Windows Update offers a driver for this exact hardware.'; ar = 'Windows Update عنده درايفر للعتاد ده بالظبط.' }
$script:Str['plan.store.label'] = @{ en = 'Use the driver already on this PC ({0})'; ar = 'استخدم الدرايفر الموجود على الكمبيوتر ({0})' }
$script:Str['plan.store.label2'] = @{ en = 'Switch to the driver already on this PC ({0})'; ar = 'غيّر للدرايفر الموجود على الكمبيوتر ({0})' }
$script:Str['plan.store.why'] = @{ en = 'A newer matching driver is already in the Windows driver store, so nothing has to be downloaded.'; ar = 'فيه درايفر أحدث مطابق موجود في driver store بتاع ويندوز، فمفيش حاجة محتاجة تتنزّل.' }
$script:Str['plan.store.why2'] = @{ en = 'A newer matching driver is already in the Windows driver store.'; ar = 'فيه درايفر أحدث مطابق موجود في driver store بتاع ويندوز.' }
$script:Str['plan.reboot.label'] = @{ en = 'Restart the PC'; ar = 'ريستارت للكمبيوتر' }
$script:Str['plan.reboot.why'] = @{ en = 'Windows has already queued the change; only a restart finishes it.'; ar = 'ويندوز حجز التغيير خلاص؛ الريستارت بس اللي بيكمله.' }
$script:Str['plan.scan.label'] = @{ en = 'Look for the hardware again'; ar = 'دوّر على العتاد تاني' }
$script:Str['plan.scan.why'] = @{ en = 'Windows may just have lost sight of the device.'; ar = 'ممكن ويندوز يكون فقد الجهاز بس.' }
$script:Str['plan.explain.label'] = @{ en = 'Read the explanation'; ar = 'اقرا الشرح' }
$script:Str['plan.explain.why'] = @{ en = 'This one is not a driver install: it needs a BIOS, firmware or signature decision, so the tool explains it instead of guessing.'; ar = 'ده مش تثبيت درايفر: محتاج قرار BIOS أو firmware أو توقيع، فالأداة بتشرح بدل ما تخمّن.' }
$script:Str['rep.unknown'] = @{ en = 'unknown'; ar = 'مش معروف' }
$script:Str['ven.vendorOf'] = @{ en = 'Vendor ({0})'; ar = 'الشركة ({0})' }
$script:Str['ven.vendorPage'] = @{ en = '{0} official driver page'; ar = 'صفحة الدرايفر الرسمية بتاعة {0}' }
$script:Str['ven.bios'] = @{ en = 'BIOS / firmware: {0}'; ar = 'BIOS / firmware: {0}' }
$script:Str['ven.biosSupport'] = @{ en = '{0} support: BIOS and drivers'; ar = 'دعم {0}: BIOS والدرايفرات' }
$script:Str['ven.whole'] = @{ en = 'Whole machine: {0}'; ar = 'الجهاز كله: {0}' }
$script:Str['ven.wholeSupport'] = @{ en = '{0} support page for this model'; ar = 'صفحة دعم {0} للموديل ده' }
$script:Str['ven.serialTag'] = @{ en = '{0}  (service tag {1})'; ar = '{0}  (سيريال {1})' }
$script:Str['ven.anyDevice'] = @{ en = 'Any device in the table below'; ar = 'أي جهاز في الجدول اللي تحت' }
$script:Str['ven.catalog'] = @{ en = 'Search the Microsoft Update Catalog'; ar = 'دوّر في Microsoft Update Catalog' }
$script:Str['pol.excl.notset'] = @{ en = 'No group policy is blocking driver updates from Windows Update.'; ar = 'مفيش group policy بتمنع تحديثات الدرايفرات من Windows Update.' }
$script:Str['pol.excl.block'] = @{ en = 'Group policy BLOCKS driver updates from Windows Update. Windows Update will not offer drivers until this is cleared.'; ar = 'فيه group policy بتمنع تحديثات الدرايفرات من Windows Update. مش هيعرض درايفرات لحد ما تتشال.' }
$script:Str['pol.excl.ok'] = @{ en = 'Policy present but not blocking driver updates.'; ar = 'السياسة موجودة بس مش بتمنع تحديثات الدرايفرات.' }
$script:Str['pol.order.notset'] = @{ en = 'Default: Windows may install drivers from Windows Update.'; ar = 'الافتراضي: ويندوز ممكن يثبّت درايفرات من Windows Update.' }
$script:Str['pol.order.0'] = @{ en = '0 = never install driver software from Windows Update.'; ar = '0 = مابيثبّتش درايفرات من Windows Update أبداً.' }
$script:Str['pol.order.1'] = @{ en = '1 = always install the best driver from Windows Update.'; ar = '1 = بيثبّت أحسن درايفر من Windows Update دايماً.' }
$script:Str['pol.order.2'] = @{ en = '2 = install from Windows Update only if the driver is not found on the PC.'; ar = '2 = يثبّت من Windows Update بس لو الدرايفر مش موجود على الكمبيوتر.' }
$script:Str['pol.order.4'] = @{ en = '4 = device installation settings set to No: Windows Update will not offer drivers.'; ar = '4 = إعدادات تثبيت الأجهزة على "لأ": Windows Update مش هيعرض درايفرات.' }
$script:Str['pol.order.other'] = @{ en = 'value {0}'; ar = 'القيمة {0}' }
$script:Str['pol.svc'] = @{ en = 'The update service as it was when this run read it. Stopped is normal here: these services start when they are needed and sit stopped the rest of the time, so this is a fact, not a fault.'; ar = 'الخدمة زي ما كانت وقت ما الجولة قريت. الوقوف عادي هنا: الخدمات دي بتقوم لما تحتاجها وبتقعد واقفة باقي الوقت، فالده حقيقة مش عيب.' }
$script:Str['pol.svcUnknown'] = @{ en = 'Could not read the service state.'; ar = 'مقدرتش أقرا حالة الخدمة.' }
$script:Str['pol.notSet'] = @{ en = '(not set)'; ar = '(مش متظبط)' }

# ---- report strings ----
$script:Str['rep.title'] = @{ en = 'PC Care report'; ar = 'تقرير PC Care' }
$script:Str['mode.scan'] = @{ en = 'Scan'; ar = 'فحص' }
$script:Str['mode.install'] = @{ en = 'Install'; ar = 'تثبيت' }
$script:Str['mode.backup'] = @{ en = 'Backup'; ar = 'نسخة احتياطية' }
$script:Str['mode.health'] = @{ en = 'Health check'; ar = 'فحص الصحة' }
$script:Str['rep.runMode'] = @{ en = 'run mode'; ar = 'نوع التشغيل' }
$script:Str['rep.summaryTitle'] = @{ en = 'In short'; ar = 'الخلاصة' }
$script:Str['rep.summaryBody'] = @{ en = 'This report lists every device on this PC with its current driver: version, date, provider and status. It also asks Windows Update itself for any newer driver for the device, and if you pick one it installs it after you confirm, then shows what actually changed.<br>What it does not cover: BIOS and firmware come from the maker of the PC, and the real graphics and chipset drivers come from NVIDIA, AMD or Intel, not from Windows Update. The official links are at the end of this report.<br>This tool does not fetch a file from any other site, does not install anything without your choice, and does not restart the PC on its own.<br>Before any install, the tool copies the drivers that are on this PC now to a folder called <code>Driver Backups</code> on the Desktop, and if that copy fails it installs nothing.<br>Every device in the table has the name of the company that makes it next to it, the link to its official page where that company publishes the driver itself, and the exact model and serial are at the top.'; ar = 'التقرير ده بيسرد كل جهاز على الكمبيوتر مع الدرايفر الحالي: الإصدار والتاريخ والشركة والحالة. وبيسأل Windows Update نفسه عن أي درايفر أحدث متاح للجهاز، ولو اخترت حاجة بيثبّتها بعد تأكيد، وبعدها بيوريك إيه اللي اتغيّر فعلاً.<br>اللي مش بيغطيه: BIOS وfirmware بتتعمل من صفحة الشركة المصنّعة، ودرايفرات كارت الشاشة والـchipset الحقيقية بتيجي من NVIDIA أو AMD أو Intel مش من Windows Update. اللينكات الرسمية في آخر التقرير.<br>الأداة دي مش بتجيب أي ملف من أي موقع تاني، ومش بتثبّت أي حاجة من غير اختيارك، ومش بتعمل ريستارت لوحدها.<br>قبل أي تثبيت، الأداة بتنسخ درايفرات الويندوز الحالية في فولدر <code>Driver Backups</code> على الديسكتوب، ولو النسخ ده فشل مش بتثبّت حاجة خالص.<br>كل جهاز في الجدول مكتوب جنبه اسم الشركة اللي بتعمله، ولينك صفحتها الرسمية لو هي بتنزل الدرايفر بنفسها، والموديل بالظبط والسيريال فوق.' }
$script:Str['rep.didTitle'] = @{ en = 'What this run did'; ar = 'اللي الجولة دي عملته' }
$script:Str['rep.didInstall'] = @{ en = 'Install run: {0} attempted, {1} reported success. See "Install results" below.<br>'; ar = 'جولة تثبيت: اتجرب {0}، و{1} قالوا نجحوا. شوف "نتائج التثبيت" تحت.<br>' }
$script:Str['rep.didBackupOk'] = @{ en = 'Before anything was installed, the drivers that were on the PC were copied to a backup folder (details below).<br>'; ar = 'قبل أي تثبيت، درايفرات الكمبيوتر اتنسخت في فولدر نسخة احتياطية (التفاصيل تحت).<br>' }
$script:Str['rep.didBackupBad'] = @{ en = 'The backup did not work, so nothing was installed.<br>'; ar = 'النسخة الاحتياطية ماعملتش، فمفيش أي حاجة اتثبتت.<br>' }
$script:Str['rep.didReadOnly'] = @{ en = 'Read-only run. Nothing was installed and nothing on this PC was changed.<br>'; ar = 'جولة قراءة بس. مفيش أي حاجة اتثبتت ومفيش أي حاجة على الكمبيوتر اتغيرت.<br>' }
$script:Str['rep.didCounts'] = @{ en = 'Devices listed: {0}. With a problem: {1}. Driver updates offered by Windows Update: {2}.'; ar = 'أجهزة في القايمة: {0}. فيها مشكلة: {1}. تحديثات درايفر عرضها Windows Update: {2}.' }
$script:Str['rep.backupTitle'] = @{ en = 'Backup of the current drivers'; ar = 'نسخة احتياطية للدرايفرات الحالية' }
$script:Str['rep.item'] = @{ en = 'Item'; ar = 'البند' }
$script:Str['rep.value'] = @{ en = 'Value'; ar = 'القيمة' }
$script:Str['rep.folder'] = @{ en = 'Folder'; ar = 'الفولدر' }
$script:Str['rep.packages'] = @{ en = 'Driver packages copied'; ar = 'عدد حزم الدرايفرات المنسوخة' }
$script:Str['rep.size'] = @{ en = 'Size on disk'; ar = 'الحجم على الديسك' }
$script:Str['rep.method'] = @{ en = 'Copied with'; ar = 'اتنسخت بـ' }
$script:Str['rep.restorePoint'] = @{ en = 'Restore point'; ar = 'نقطة الاستعادة' }
$script:Str['rep.result'] = @{ en = 'Result'; ar = 'النتيجة' }
$script:Str['rep.backupOk'] = @{ en = 'backup complete'; ar = 'النسخة الاحتياطية كاملة' }
$script:Str['rep.backupBad'] = @{ en = 'backup failed - nothing was installed'; ar = 'النسخة الاحتياطية فشلت - مفيش أي حاجة اتثبتت' }
$script:Str['rep.restoreTitle'] = @{ en = 'If a device stops working after a driver update'; ar = 'لو جهاز بطل يشتغل بعد تحديث درايفر' }
$script:Str['rep.restore1'] = @{ en = 'Device Manager &rarr; right-click the device &rarr; Properties &rarr; Driver &rarr; <b>Roll back driver</b>. This works while Windows still keeps the previous driver, which is usually right after the update.'; ar = 'Device Manager &rarr; رايت كليك على الجهاز &rarr; Properties &rarr; Driver &rarr; <b>Roll back driver</b>. ده بيشتغل طول ما ويندوز لسه محتفظ بالدرايفر القديم، وده غالباً بعد التحديث على طول.' }
$script:Str['rep.restore2'] = @{ en = 'If that button is greyed out: Device Manager &rarr; right-click the device &rarr; Update driver &rarr; Browse my computer &rarr; pick the backup folder above (tick Include subfolders) &rarr; Next.'; ar = 'لو الزرار ده مش متاح: Device Manager &rarr; رايت كليك على الجهاز &rarr; Update driver &rarr; Browse my computer &rarr; اختار فولدر النسخة الاحتياطية اللي فوق (علّم على Include subfolders) &rarr; Next.' }
$script:Str['rep.restore3'] = @{ en = 'Start &rarr; "Create a restore point" &rarr; System Restore &rarr; choose the point named "PC Care".'; ar = 'Start &rarr; "Create a restore point" &rarr; System Restore &rarr; اختار النقطة اللي اسمها "PC Care".' }
$script:Str['rep.restore4'] = @{ en = 'If the screen or the network stops working: hold Shift while clicking Restart to get into Safe Mode, then do step 1 or 2 there.'; ar = 'لو الشاشة أو الشبكة بطلت تشتغل: دوس Restart وانت ماسك Shift عشان تدخل Safe Mode، وبعدها اعمل خطوة 1 أو 2 هناك.' }
$script:Str['rep.sysTitle'] = @{ en = 'This computer'; ar = 'الكمبيوتر ده' }
$script:Str['rep.windows'] = @{ en = 'Windows'; ar = 'ويندوز' }
$script:Str['rep.make'] = @{ en = 'Make and model'; ar = 'الماركة والموديل' }
$script:Str['rep.modelWindows'] = @{ en = 'Model as Windows reports it'; ar = 'الموديل زي ما ويندوز بيقوله' }
$script:Str['rep.serial'] = @{ en = 'Service tag / serial'; ar = 'السيريال' }
$script:Str['rep.board'] = @{ en = 'Main board'; ar = 'البوردة' }
$script:Str['rep.cpu'] = @{ en = 'Processor'; ar = 'المعالج' }
$script:Str['rep.ram'] = @{ en = 'Memory'; ar = 'الرام' }
$script:Str['rep.bios'] = @{ en = 'BIOS'; ar = 'BIOS' }
$script:Str['rep.gpu'] = @{ en = 'Graphics'; ar = 'كارت الشاشة' }
$script:Str['rep.gpuDriver'] = @{ en = 'Graphics driver'; ar = 'درايفر كارت الشاشة' }
$script:Str['rep.updTitle'] = @{ en = 'Driver updates from Windows Update'; ar = 'تحديثات الدرايفرات من Windows Update' }
$script:Str['rep.noUpdates'] = @{ en = 'Windows Update is not offering a newer driver for this PC right now.'; ar = 'Windows Update مش عارض درايفر أحدث للكمبيوتر ده دلوقتي.' }
$script:Str['rep.lastSearchMsg'] = @{ en = 'Last search message: {0}'; ar = 'آخر رسالة من البحث: {0}' }
$script:Str['rep.noUpdatesWhy'] = @{ en = 'That is normal. Windows Update only carries drivers that a vendor has published to it, and it never carries BIOS or firmware. For graphics, chipset and BIOS use the official vendor pages at the end of this report.'; ar = 'ده طبيعي. Windows Update بيشيل بس الدرايفرات اللي الشركة نشرتها عليه، وعمره ما بيشيل BIOS أو firmware. لكارت الشاشة والـchipset والـBIOS استخدم صفحات الشركات الرسمية في آخر التقرير.' }
$script:Str['rep.colNo'] = @{ en = '#'; ar = '#' }
$script:Str['rep.colUpdate'] = @{ en = 'Update'; ar = 'التحديث' }
$script:Str['rep.colVersion'] = @{ en = 'Version'; ar = 'الإصدار' }
$script:Str['rep.colSize'] = @{ en = 'Size'; ar = 'الحجم' }
$script:Str['rep.colDeviceOnPc'] = @{ en = 'Device on this PC'; ar = 'الجهاز على الكمبيوتر' }
$script:Str['rep.colDate'] = @{ en = 'Driver date'; ar = 'تاريخ الدرايفر' }
$script:Str['rep.instTitle'] = @{ en = 'Install results'; ar = 'نتائج التثبيت' }
$script:Str['rep.colDownload'] = @{ en = 'Download'; ar = 'التحميل' }
$script:Str['rep.colInstall'] = @{ en = 'Install'; ar = 'التثبيت' }
$script:Str['rep.colError'] = @{ en = 'Error code'; ar = 'كود الخطأ' }
$script:Str['rep.colRestart'] = @{ en = 'Restart needed'; ar = 'محتاج ريستارت' }
$script:Str['rep.colNote'] = @{ en = 'Note'; ar = 'ملاحظة' }
$script:Str['rep.yes'] = @{ en = 'yes'; ar = 'أيوه' }
$script:Str['rep.no'] = @{ en = 'no'; ar = 'لأ' }
$script:Str['rep.chgTitle'] = @{ en = 'What changed on the devices'; ar = 'اللي اتغير على الأجهزة' }
$script:Str['rep.colBefore'] = @{ en = 'Before'; ar = 'قبل' }
$script:Str['rep.colAfter'] = @{ en = 'After'; ar = 'بعد' }
$script:Str['rep.colStatusBefore'] = @{ en = 'Status before'; ar = 'الحالة قبل' }
$script:Str['rep.colStatusAfter'] = @{ en = 'Status after'; ar = 'الحالة بعد' }
$script:Str['rep.chgNote'] = @{ en = 'A driver version can stay the same until the PC restarts. If nothing changed here and an install reported success, restart and check again.'; ar = 'إصدار الدرايفر ممكن يفضل زي ما هو لحد ما الكمبيوتر يعمل ريستارت. لو مفيش حاجة اتغيرت هنا والتثبيت قال إنه نجح، اعمل ريستارت وشوف تاني.' }
$script:Str['rep.probTitle'] = @{ en = 'Devices with a problem'; ar = 'أجهزة فيها مشكلة' }
$script:Str['rep.colProblemCode'] = @{ en = 'Problem code'; ar = 'كود المشكلة' }
$script:Str['rep.colKind'] = @{ en = 'Kind of problem'; ar = 'نوع المشكلة' }
$script:Str['rep.colCanDo'] = @{ en = 'What the tool can do'; ar = 'الأداة تقدر تعمل إيه' }
$script:Str['rep.probNote'] = @{ en = 'The tool classifies the code by its documented name and by the state of the device, so a code it has never seen still lands in the right kind. Right-click a device in the window to fix it, or press Fix all safe.'; ar = 'الأداة بتصنّف الكود باسمه الموثّق وبحالة الجهاز، فحتى الكود اللي عمرها ما شافته بيتحط في النوع الصح. رايت كليك على الجهاز في النافذة عشان تصلحه، أو دوس إصلاح الآمن.' }
$script:Str['rep.fixTitle'] = @{ en = 'What the tool tried on problem devices'; ar = 'اللي الأداة جرّبته على الأجهزة اللي فيها مشكلة' }
$script:Str['rep.colStep'] = @{ en = 'Step'; ar = 'الخطوة' }
$script:Str['rep.fixNote'] = @{ en = 'Every step here was started by hand and nothing was deleted. A step that did not change anything is listed too, so the next person can see what was already tried.'; ar = 'كل خطوة هنا اتبدأت بإيدك ومفيش أي حاجة اتمسحت. والخطوة اللي ماغيرتش حاجة مكتوبة كمان، عشان اللي بعدك يشوف إيه اللي اتجرب.' }
$script:Str['rep.allTitle'] = @{ en = 'All devices and current drivers'; ar = 'كل الأجهزة والدرايفرات الحالية' }
$script:Str['rep.colInf'] = @{ en = 'INF'; ar = 'INF' }
$script:Str['rep.colPage'] = @{ en = 'Official page'; ar = 'الصفحة الرسمية' }
$script:Str['rep.allNote'] = @{ en = 'The last column opens that vendor''s own driver page where the vendor publishes one. Where it says "maker", the driver comes from the PC maker for this exact model, not from the vendor.'; ar = 'العمود الأخير بيفتح صفحة الدرايفر بتاعة الشركة نفسها لو هي بتنشرها. ولما بيقول "maker"، يعني الدرايفر جاي من صانع الكمبيوتر للموديل ده بالظبط، مش من الشركة.' }
$script:Str['rep.vendorTitle'] = @{ en = 'Where the real driver comes from'; ar = 'الدرايفر الحقيقي بييجي منين' }
$script:Str['rep.vendorNote'] = @{ en = 'Windows Update is not the source for these. These are the official vendor pages only.'; ar = 'Windows Update مش المصدر للحاجات دي. دي صفحات الشركات الرسمية بس.' }
$script:Str['rep.colHardware'] = @{ en = 'Hardware'; ar = 'العتاد' }
$script:Str['rep.colCurrent'] = @{ en = 'Current driver'; ar = 'الدرايفر الحالي' }
$script:Str['rep.colSource'] = @{ en = 'Source'; ar = 'المصدر' }
$script:Str['rep.diagTitle'] = @{ en = 'Diagnostics'; ar = 'التشخيص' }
$script:Str['rep.colMeaning'] = @{ en = 'Meaning'; ar = 'المعنى' }
$script:Str['rep.diagWuSearch'] = @{ en = 'Windows Update search'; ar = 'بحث Windows Update' }
$script:Str['rep.diagWuSearchWhy'] = @{ en = 'Query used for the driver search.'; ar = 'الاستعلام اللي استخدم في البحث عن الدرايفرات.' }
$script:Str['rep.diagWuMsg'] = @{ en = 'Windows Update message'; ar = 'رسالة Windows Update' }
$script:Str['rep.diagWuMsgWhy'] = @{ en = 'Last error reported by the search.'; ar = 'آخر خطأ قاله البحث.' }
$script:Str['rep.diagWuItems'] = @{ en = 'Windows Update items seen'; ar = 'عناصر Windows Update اللي اتشافت' }
$script:Str['rep.diagWuItemsWhy'] = @{ en = 'Everything the last search returned, before filtering to drivers.'; ar = 'كل اللي رجع من آخر بحث، قبل الفلترة على الدرايفرات.' }
$script:Str['rep.diagVersion'] = @{ en = 'Tool version'; ar = 'نسخة الأداة' }
$script:Str['rep.diagVersionWhy'] = @{ en = 'Version of the tool that wrote this report.'; ar = 'نسخة الأداة اللي كتبت التقرير ده.' }
$script:Str['rep.diagLatest'] = @{ en = 'Latest release on GitHub'; ar = 'آخر نسخة على GitHub' }
$script:Str['rep.diagLatestWhy'] = @{ en = 'Checked {0} (at most once a day).'; ar = 'اتأكد في {0} (مرة واحدة في اليوم بالكتير).' }
$script:Str['rep.diagLog'] = @{ en = 'Log file'; ar = 'ملف اللوج' }
$script:Str['rep.diagLogWhy'] = @{ en = 'Every run appends its steps, warnings and errors to this file.'; ar = 'كل جولة بتضيف خطواتها وتحذيراتها وأخطائها في الملف ده.' }
$script:Str['rep.noLog'] = @{ en = '(no log file could be created)'; ar = '(ملف اللوج ماعرفش يتعمل)' }
$script:Str['rep.warnTitle'] = @{ en = 'Warnings during this run'; ar = 'تحذيرات في الجولة دي' }
$script:Str['rep.limitsTitle'] = @{ en = 'What this tool does not do'; ar = 'اللي الأداة دي مابتعملهوش' }
$script:Str['rep.limit1'] = @{ en = 'It does not download drivers from anywhere except Windows Update.'; ar = 'مش بتنزّل درايفرات من أي مكان غير Windows Update.' }
$script:Str['rep.limit2'] = @{ en = 'It does not update BIOS or firmware. That is done from the maker page linked above.'; ar = 'مش بتحدّث BIOS أو firmware. ده بيتعمل من صفحة الصانع اللي فوق.' }
$script:Str['rep.limit3'] = @{ en = 'It does not install vendor graphics or chipset packages. Those are the vendor links above.'; ar = 'مش بتثبّت حزم كارت الشاشة أو الـchipset من الشركة. دي اللينكات اللي فوق.' }
$script:Str['rep.limit4'] = @{ en = 'It does not restart the PC. It tells you when a restart is needed.'; ar = 'مش بتعمل ريستارت للكمبيوتر. بتقولك بس لما يكون محتاج ريستارت.' }
$script:Str['rep.limit5'] = @{ en = 'It does not put an old driver back for you. It copies the current drivers out first and the steps above say how to use that copy.'; ar = 'مش بترجّع درايفر قديم لوحدها. بتنسخ الدرايفرات الحالية الأول والخطوات اللي فوق بتقول إزاي تستخدم النسخة دي.' }
$script:Str['rep.limit6'] = @{ en = 'It cannot offer a driver that no vendor has published to Windows Update for this device.'; ar = 'مش بتقدر تعرض درايفر مفيش شركة نشرته على Windows Update للجهاز ده.' }
$script:Str['rep.limit7'] = @{ en = 'It needs an internet connection to search Windows Update.'; ar = 'محتاجة نت عشان تسأل Windows Update.' }
$script:Str['rep.logTitle'] = @{ en = 'Run log'; ar = 'لوج الجولة' }
$script:Str['rep.footer'] = @{ en = 'PC Care {0} &middot; report written {1}'; ar = 'PC Care {0} &middot; التقرير اتكتب {1}' }

$script:Str['bulk.none']       = @{ en = 'No device here can be helped with a safe automatic step.'; ar = 'مفيش جهاز هنا ينفع نساعده بخطوة أوتوماتيك آمنة.' }
$script:Str['bulk.noneSkipped'] = @{ en = 'Devices with a problem that are display, network, storage or input: {0}. They are left for you to look at one by one.'; ar = 'أجهزة فيها مشكلة من نوع شاشة أو شبكة أو تخزين أو إدخال: {0}. سايبينهملك تشوفهم واحد واحد.' }
$script:Str['bulk.ask'] = @{ en = 'One safe step for each of these devices ({0}):'; ar = 'خطوة آمنة واحدة لكل واحد من الأجهزة دي ({0}):' }
$script:Str['bulk.skipped'] = @{ en = 'Problem devices skipped: {0}. Display, network, storage and input devices are never touched in bulk.'; ar = 'أجهزة فيها مشكلة اتخطت: {0}. أجهزة الشاشة والشبكة والتخزين والإدخال مابنلمسهاش في الإصلاح الجماعي.' }
$script:Str['bulk.safety']     = @{ en = 'No driver is deleted, no registry is changed, and the PC is not restarted.'; ar = 'مفيش درايفر بيتمسح، ومفيش ريجستري بيتعدل، والكمبيوتر مابيعملش ريستارت.' }
$script:Str['bulk.offPurpose'] = @{ en = 'Devices turned off on purpose: {0}. They were left alone.'; ar = 'أجهزة متوقفة عن قصد: {0}. محدش لمسهم.' }
$script:Str['bulk.notThere'] = @{ en = 'Devices not connected: {0}. There was nothing to fix.'; ar = 'أجهزة مش موصولة: {0}. مفيش حاجة تتصلح.' }
$script:Str['bulk.summary'] = @{ en = 'Steps run: {0}.'; ar = 'خطوات اتشغلت: {0}.' }
$script:Str['bulk.allOk']      = @{ en = ' All reported success.'; ar = ' كلهم قالوا نجحوا.' }
$script:Str['bulk.someBad']    = @{ en = ' Some reported a problem: {0}'; ar = ' فيهم اللي قال فيه مشكلة: {0}' }
$script:Str['bulk.still']      = @{ en = ' Devices still showing a problem: {0}.'; ar = ' أجهزة لسه فيها مشكلة: {0}.' }
$script:Str['page.vendor']     = @{ en = 'Vendor: {0}'; ar = 'الشركة: {0}' }
$script:Str['page.makerOnly']  = @{ en = 'This vendor does not publish this driver itself, so it comes from the maker of the PC, for this exact model.'; ar = 'الشركة دي مش بتنزل الدرايفر ده بنفسها، فبييجي من صانع الكمبيوتر نفسه ومخصوص للموديل ده بالظبط.' }
$script:Str['page.model']      = @{ en = 'Model: {0}'; ar = 'الموديل: {0}' }
$script:Str['page.serial']     = @{ en = 'Service tag / serial: {0}'; ar = 'السيريال: {0}' }
$script:Str['page.openOem']    = @{ en = 'Open the {0} support page?'; ar = 'أفتح صفحة الدعم بتاعة {0}؟' }

$script:Str['lbl.show']             = @{ en = 'Show:'; ar = 'وريّني:' }
$script:Str['menu.fix']             = @{ en = 'Fix this device...'; ar = 'إصلاح الجهاز ده...' }
$script:Str['menu.page']            = @{ en = 'Open the official driver page'; ar = 'افتح صفحة الدرايفر الرسمية' }
$script:Str['menu.copy']            = @{ en = 'Copy device name and hardware id'; ar = 'انسخ اسم الجهاز والـhardware id' }
$script:Str['status.scanNotStart']  = @{ en = 'The scan could not start.'; ar = 'الفحص مابدأش.' }
$script:Str['status.installNoPerm'] = @{ en = 'The install did not start. If Windows asked for permission and it was refused, nothing was installed.'; ar = 'التثبيت مابدأش. لو ويندوز طلب صلاحية واترفضت، مفيش أي حاجة اتثبتت.' }
$script:Str['status.logFile']       = @{ en = 'Log file: {0}'; ar = 'ملف اللوج: {0}' }
$script:Str['status.copied']        = @{ en = 'Copied the device details to the clipboard.'; ar = 'بيانات الجهاز اتنسخت.' }
$script:Str['status.logMissing']    = @{ en = 'The log file could not be created on this PC. Nothing was written.'; ar = 'ملف اللوج ماعرفش يتعمل على الكمبيوتر. مفيش حاجة اتكتبت.' }
$script:Str['status.logHere']       = @{ en = 'The log is here:'; ar = 'اللوج هنا:' }
$script:Str['status.noFinish']      = @{ en = 'The backup did not finish.'; ar = 'النسخة الاحتياطية ماكملتش.' }
$script:Str['status.noReason']      = @{ en = 'No reason was reported.'; ar = 'مفيش سبب اتقال.' }
$script:Str['status.prepareFail']   = @{ en = 'Could not prepare the install.'; ar = 'مقدرتش أجهّز التثبيت.' }
$script:Str['dlg.message']          = @{ en = 'Message: {0}'; ar = 'الرسالة: {0}' }
$script:Str['dlg.fixAll.title']     = @{ en = 'Fix all'; ar = 'إصلاح الكل' }
$script:Str['dlg.fixAllSafe.title'] = @{ en = 'Fix all safe problems'; ar = 'إصلاح كل المشاكل الآمنة' }
$script:Str['dlg.driverPage.title'] = @{ en = 'Driver page'; ar = 'صفحة الدرايفر' }
$script:Str['dlg.risky.title']      = @{ en = 'Risky device'; ar = 'جهاز حسّاس' }
$script:Str['dlg.pickDevice']       = @{ en = 'Pick a device in the list first.'; ar = 'اختار جهاز من القايمة الأول.' }
$script:Str['dlg.stillWorking']     = @{ en = 'Still working. Wait for it to finish, then close.'; ar = 'لسه شغال. استنى يخلص وبعدها اقفل.' }
$script:Str['dlg.savedOk']          = @{ en = 'Saved.'; ar = 'اتحفظ.' }
$script:Str['dlg.saveFailed']       = @{ en = 'The setting could not be saved. Check that the program folder can be written to.'; ar = 'الإعداد ماتحفظش. اتأكد إن فيه صلاحية كتابة في فولدر البرنامج.' }

# fix panel keys
$script:Str['fix.title']            = @{ en = 'Fix a device'; ar = 'إصلاح جهاز' }
$script:Str['fix.statusWord']       = @{ en = 'status'; ar = 'الحالة' }
$script:Str['fix.skip']             = @{ en = 'Skip this step'; ar = 'تخطى الخطوة دي' }
$script:Str['fix.page']             = @{ en = 'Official page'; ar = 'الصفحة الرسمية' }
$script:Str['fix.noSafeStep']       = @{ en = 'No safe step left for this device'; ar = 'مفيش خطوة آمنة فاضلة للجهاز ده' }
$script:Str['fix.noSafeWhy']        = @{ en = 'The tool has done what it can without deleting a driver or editing the registry. Use the official page for a driver from the maker.'; ar = 'الأداة عملت اللي تقدر عليه من غير ما تمسح درايفر أو تعدل الريجستري. استخدم الصفحة الرسمية عشان تجيب الدرايفر من الشركة.' }
$script:Str['fix.nothingMore']      = @{ en = 'Nothing more to try'; ar = 'مفيش حاجة تانية تتجرب' }
$script:Str['fix.stepOf']           = @{ en = 'Step {0} of {1}: {2}'; ar = 'خطوة {0} من {1}: {2}' }
$script:Str['fix.nothingToRun']     = @{ en = 'Nothing to run for this one'; ar = 'مفيش حاجة تتشغل للخطوة دي' }
$script:Str['fix.nothingRun']       = @{ en = 'Nothing to run for this one.'; ar = 'مفيش حاجة تتشغل للخطوة دي.' }
$script:Str['fix.ticked']           = @{ en = 'Ticked in the main window. Close this panel and press Install selected there: it takes the backup first, then installs this driver.'; ar = 'اتعلم عليها في النافذة الأساسية. اقفل اللوحة دي ودوس ثبّت المختار هناك: هياخد نسخة احتياطية الأول وبعدها يثبّت الدرايفر ده.' }
$script:Str['fix.goneFromList']     = @{ en = 'That update is not in the list any more.'; ar = 'التحديث ده مش في القايمة خلاص.' }
$script:Str['fix.riskyAsk']         = @{ en = 'This is a {0} device.' + "`r`n`r`n" + '{1}' + "`r`n`r`n" + 'If it goes wrong the screen, the network or the disk may misbehave until the next restart. Continue?'; ar = 'ده جهاز من نوع {0}.' + "`r`n`r`n" + '{1}' + "`r`n`r`n" + 'لو حصلت مشكلة، الشاشة أو الشبكة أو الهارد ممكن يبوظوا لحد الريستارت الجاي. أكمل؟' }
$script:Str['fix.working']          = @{ en = 'Working...'; ar = 'بيشتغل...' }
$script:Str['fix.fixed']            = @{ en = 'Fixed'; ar = 'اتصلح' }
$script:Str['fix.fixedWhy']         = @{ en = 'Windows no longer reports a problem for this device.'; ar = 'ويندوز مابقاش بيقول إن فيه مشكلة في الجهاز ده.' }
$script:Str['fix.doneArrow']        = @{ en = 'Done. {0} -> {1}.'; ar = 'خلص. {0} -> {1}.' }
$script:Str['fix.stepRan']          = @{ en = 'The step ran'; ar = 'الخطوة اشتغلت' }
$script:Str['fix.stepFailed']       = @{ en = 'The step did not finish: {0}'; ar = 'الخطوة ماكملتش: {0}' }
$script:Str['fix.nowIs']            = @{ en = '{0}. Now: {1}.'; ar = '{0}. دلوقتي: {1}.' }
$script:Str['fix.noSafeLeft']       = @{ en = ' No safe step left; use the official page.'; ar = ' مفيش خطوة آمنة فاضلة؛ استخدم الصفحة الرسمية.' }
$script:Str['fix.noCode']           = @{ en = 'no problem code'; ar = 'مفيش كود مشكلة' }
$script:Str['fix.evBound']          = @{ en = 'Driver bound: {0}'; ar = 'الدرايفر المرتبط: {0}' }
$script:Str['fix.evNone']           = @{ en = 'Driver bound: none'; ar = 'الدرايفر المرتبط: مفيش' }
$script:Str['fix.evWu']             = @{ en = 'Windows Update offers: {0}  version {1}'; ar = 'Windows Update عنده: {0}  إصدار {1}' }
$script:Str['fix.evWuNone']         = @{ en = 'Windows Update offers: nothing for this device right now'; ar = 'Windows Update ماعندهوش حاجة للجهاز ده دلوقتي' }
$script:Str['fix.evStore']          = @{ en = 'Already on this PC in the driver store: {0}  ({1})'; ar = 'موجود على الكمبيوتر في driver store: {0}  ({1})' }
$script:Str['fix.evOff']            = @{ en = 'The device is switched off in Windows'; ar = 'الجهاز متقفل في ويندوز' }
$script:Str['fix.evRisky']          = @{ en = 'This is a display, network, storage or input device: it gets an extra confirmation'; ar = 'ده جهاز شاشة أو شبكة أو تخزين أو إدخال: بياخد تأكيد زيادة' }
$script:Str['fix.resultRan']        = @{ en = 'ran'; ar = 'اشتغلت' }
$script:Str['fix.resultFailed']     = @{ en = 'failed: {0}'; ar = 'فشلت: {0}' }

function Get-LogPath {
    $candidates = New-Object System.Collections.ArrayList

    $toolDir = ''
    try { $toolDir = Split-Path -Parent (Get-WorkerScript) } catch { $toolDir = '' }
    if ($toolDir) { $null = $candidates.Add((Join-Path $toolDir 'PCCare.log')) }

    $local = ''
    try { $local = [string]$env:LOCALAPPDATA } catch { $local = '' }
    if ($local) { $null = $candidates.Add((Join-Path (Join-Path $local 'PCCare') 'PCCare.log')) }

    $temp = ''
    try { $temp = [string]$env:TEMP } catch { $temp = '' }
    if ($temp) { $null = $candidates.Add((Join-Path $temp 'PCCare.log')) }

    foreach ($c in $candidates) {
        try {
            $dir = Split-Path -Parent $c
            if ($dir -and -not (Test-Path -LiteralPath $dir)) {
                $null = New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop
            }
            [System.IO.File]::AppendAllText($c, '', (New-Object System.Text.UTF8Encoding($false)))
            return $c
        } catch { continue }
    }
    return ''
}

function Invoke-LogRotation {
    param([string]$Path)
    try {
        if (-not $Path) { return }
        if (-not (Test-Path -LiteralPath $Path)) { return }
        $len = 0
        try { $len = (Get-Item -LiteralPath $Path).Length } catch { $len = 0 }
        if ($len -lt 524288) { return }

        $dir = Split-Path -Parent $Path
        $name = [System.IO.Path]::GetFileNameWithoutExtension($Path)
        $ext = [System.IO.Path]::GetExtension($Path)
        $old = Join-Path $dir ($name + '.1' + $ext)

        if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force -ErrorAction SilentlyContinue }
        Move-Item -LiteralPath $Path -Destination $old -Force -ErrorAction SilentlyContinue
    } catch { }
}

function Write-LogFile {
    param([string]$Text)

    $path = [string]$script:LogPath
    if (-not $path) { return }

    $line = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  [' + [string]$script:LogRole + '] ' + $Text + "`r`n"

    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        $mutex = $null
        $got = $false
        try {
            $mutex = New-Object System.Threading.Mutex($false, 'Local\DriverToolLogWrite')
            try { $got = $mutex.WaitOne(1500) } catch { $got = $false }
            [System.IO.File]::AppendAllText($path, $line, (New-Object System.Text.UTF8Encoding($false)))
            return
        } catch {
            Start-Sleep -Milliseconds 120
        } finally {
            if ($got) { try { $mutex.ReleaseMutex() } catch { } }
            if ($mutex) { try { $mutex.Dispose() } catch { } }
        }
    }
}

function Initialize-Log {
    param([string]$Role, [switch]$Rotate)

    $script:LogRole = $Role
    $p = Get-LogPath
    $script:LogPath = $p
    if (-not $p) { return }
    if ($Rotate) { Invoke-LogRotation -Path $p }
}

function Log-Line {
    param([string]$Text)
    $null = $script:LogLines.Add((Get-Date).ToString('HH:mm:ss') + '  ' + $Text)
    Write-LogFile $Text
}

function Ok-Line {
    param([string]$Text)
    Log-Line ('OK   ' + $Text)
}

function Warn-Line {
    param([string]$Text)
    $null = $script:Warnings.Add($Text)
    Log-Line ('WARN ' + $Text)
}

function Fmt-Date {
    param([object]$Value)
    if ($null -eq $Value) { return '' }
    try { return ([datetime]$Value).ToString('yyyy-MM-dd') } catch { return [string]$Value }
}

function Test-Admin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $pr = New-Object Security.Principal.WindowsPrincipal($id)
        return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Get-FourPartVersion {
    param([string]$Text)
    $v = ''
    if ($Text) { $v = ([string]$Text).Trim() }
    $v = $v -replace '^[vV]', ''
    if ($v -notmatch '^\d+(\.\d+){1,3}$') { $v = '1.0' }
    $out = $v
    while ((($out -split '\.').Count) -lt 4) { $out = $out + '.0' }
    return $out
}

function Get-ChecksumForFile {
    param([string[]]$Lines, [string]$Name)
    if (-not $Name) { return '' }
    foreach ($line in $Lines) {
        $text = [string]$line
        if (-not $text) { continue }
        $hex = [regex]::Match($text, '[0-9a-fA-F]{64}')
        if (-not $hex.Success) { continue }
        $rest = $text.Replace($hex.Value, ' ').Trim().TrimStart('*').Trim()
        if ($rest -and ((Split-Path -Leaf $rest) -eq $Name)) { return $hex.Value.ToLowerInvariant() }
    }
    return ''
}

function Get-AppIconPath {
    $base = ''
    try { if ($PSCommandPath) { $base = Split-Path -Parent $PSCommandPath } } catch { $base = '' }
    if (-not $base) {
        try { $base = Split-Path -Parent ([System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) } catch { $base = '' }
    }
    if (-not $base) { return '' }
    $p = Join-Path $base 'PCCare.ico'
    if (Test-Path -LiteralPath $p) { return $p }
    return ''
}

function Get-OutDir {
    $desktop = ''
    try { $desktop = [Environment]::GetFolderPath('Desktop') } catch { }
    if ($desktop -and (Test-Path -LiteralPath $desktop)) { return $desktop }
    if ($PSCommandPath) { return (Split-Path -Parent $PSCommandPath) }
    return (Get-Location).Path
}

function Get-SelfPath {
    # The .ps1 when this runs as a script, the .exe when it was compiled.
    if ($PSCommandPath -and ($PSCommandPath -like '*.ps1')) { return $PSCommandPath }
    try {
        $exe = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        if ($exe) { return [string]$exe }
    } catch { }
    return ''
}

# =====================================================================
# Administrator rights at start-up.
# One test, once, before anything that reads a disk. When Windows did not
# start this program with administrator rights, it starts itself again
# with the same arguments and the same working directory, and this copy
# leaves the window to that one. The copy it starts carries -Relaunched
# and never asks again, so a wrong answer from the test cannot make a
# chain of windows. Saying no to the Windows prompt is not an error: this
# copy carries on, and every section that needs the rights says so in its
# own neutral wording.
# =====================================================================
function Get-TempFilePath {
    param([string]$Name)
    $temp = ''
    try { $temp = [string]$env:TEMP } catch { $temp = '' }
    if (-not $temp) { try { $temp = [System.IO.Path]::GetTempPath() } catch { $temp = '' } }
    if (-not $temp) { return '' }
    return (Join-Path $temp $Name)
}

function Get-ElevateMarkerPath { return (Get-TempFilePath 'drivertool-elevate.marker') }
function Get-ElevatedSignalPath { return (Get-TempFilePath 'drivertool-elevated.ok') }

function Write-ElevatedSignal {
    # The first thing the elevated copy does: say that it is alive. The copy
    # that started it is waiting for exactly this before it closes itself.
    try {
        $p = Get-ElevatedSignalPath
        if (-not $p) { return }
        [System.IO.File]::WriteAllText($p, ([string]$PID + ' ' + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')), (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
}

function Get-SelfRelaunchPlan {
    # The same program, the same arguments, the same working directory.
    param([switch]$Relaunched)

    $plan = @{ FileName = ''; Arguments = ''; WorkingDirectory = ''; HideWindow = $false }
    $self = Get-SelfPath
    if (-not $self) { return $plan }
    try { $plan.WorkingDirectory = (Get-Location).Path } catch { $plan.WorkingDirectory = '' }

    $tail = ''
    if ($Mode) { $tail = $tail + ' -Mode ' + $Mode }
    if ($Mode -eq 'Worker') {
        if ($WorkerTask) { $tail = $tail + ' -WorkerTask ' + $WorkerTask }
        if ($OutFile) { $tail = $tail + ' -OutFile "' + $OutFile + '"' }
        if ($PickFile) { $tail = $tail + ' -PickFile "' + $PickFile + '"' }
    }
    if ($Relaunched) { $tail = $tail + ' -Relaunched' }

    if ($self -like '*.exe') {
        $plan.FileName = $self
        $plan.Arguments = $tail.Trim()
        return $plan
    }
    $plan.FileName = 'powershell.exe'
    $plan.Arguments = ('-NoProfile -ExecutionPolicy Bypass -STA -File "' + $self + '"' + $tail)
    $plan.HideWindow = $true
    return $plan
}

function Invoke-SelfElevation {
    param([switch]$Relaunched)

    $result = @{ action = 'continue'; why = '' }

    if ($Relaunched) {
        $result.why = 'this copy was started by the administrator relaunch, so it does not ask again'
        Write-ElevatedSignal
        return $result
    }
    if (Test-Admin) {
        $result.why = 'already started with administrator rights'
        return $result
    }

    # Second defence, after the test above and the argument: a relaunch that
    # happened a moment ago and left nothing behind is not repeated.
    $marker = Get-ElevateMarkerPath
    if ($marker -and (Test-Path -LiteralPath $marker)) {
        $age = -1.0
        try { $age = ((Get-Date) - (Get-Item -LiteralPath $marker).LastWriteTime).TotalSeconds } catch { $age = -1.0 }
        if ($age -ge 0 -and $age -lt 60) {
            $result.why = 'a relaunch was already tried ' + [string][int]$age + ' seconds ago, so this copy carries on instead of asking again'
            return $result
        }
    }

    $plan = Get-SelfRelaunchPlan -Relaunched
    if (-not $plan.FileName) {
        $result.why = 'the path of this program could not be worked out, so it carries on without administrator rights'
        return $result
    }

    # What the same read gives without the rights, kept so the health card can
    # show both attempts: that is the difference the person needs to see.
    try { Save-DriveProbe } catch { }

    $signal = Get-ElevatedSignalPath
    try { if ($signal -and (Test-Path -LiteralPath $signal)) { Remove-Item -LiteralPath $signal -Force -ErrorAction SilentlyContinue } } catch { }
    try {
        if ($marker) {
            [System.IO.File]::WriteAllText($marker, ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  ' + $plan.FileName + ' ' + $plan.Arguments), (New-Object System.Text.UTF8Encoding($false)))
        }
    } catch { }

    try {
        # the same working directory when it is known; an empty one is not passed
        # at all, because Start-Process refuses it
        $wd = ''
        try { $wd = [string]$plan.WorkingDirectory } catch { $wd = '' }
        $common = @{ FilePath = $plan.FileName; ArgumentList = $plan.Arguments; Verb = 'RunAs' }
        if ($wd) { $common['WorkingDirectory'] = $wd }
        if ($plan.HideWindow) { $common['WindowStyle'] = 'Hidden' }
        Start-Process @common | Out-Null
        Log-Line ('administrator: asked Windows to start this program again with administrator rights: ' + $plan.FileName + ' ' + $plan.Arguments)
    } catch {
        $code = 0
        try { $code = [int]$_.Exception.NativeErrorCode } catch { $code = 0 }
        $msg = ''
        try { $msg = (Get-OneLine $_.Exception.Message) } catch { $msg = '' }
        if ($code -eq 1223 -or $msg -like '*canceled*' -or $msg -like '*cancelled*') {
            $result.why = 'the Windows administrator prompt was refused, so this copy carries on without administrator rights'
        } else {
            $result.why = 'the elevated copy could not be started (' + $msg + '), so this copy carries on without administrator rights'
        }
        Log-Line ('administrator: ' + $result.why)
        return $result
    }

    $waited = 0
    while ($waited -lt 80) {
        if ($signal -and (Test-Path -LiteralPath $signal)) {
            $result.action = 'relaunch'
            $result.why = 'the elevated copy reported in, so this copy closes'
            Log-Line 'administrator: the elevated copy started; this copy closes and leaves it the window'
            return $result
        }
        Start-Sleep -Milliseconds 250
        $waited = $waited + 1
    }

    $result.why = 'the elevated copy did not report in within 20 seconds, so this copy carries on without administrator rights'
    Log-Line ('administrator: ' + $result.why)
    return $result
}

function Get-WorkerScript {
    $self = Get-SelfPath
    if ($self) { return $self }
    return (Join-Path (Get-Location).Path 'PCCare.ps1')
}

function Get-WorkerLaunch {
    param([string]$Task, [string]$OutPath, [string]$PicksPath, [switch]$CheckOnly)

    $self = Get-SelfPath
    $envs = @{}
    $envs['DRIVERTOOL_MODE'] = 'Worker'
    $envs['DRIVERTOOL_TASK'] = $Task
    if ($OutPath) { $envs['DRIVERTOOL_OUT'] = $OutPath }
    if ($PicksPath) { $envs['DRIVERTOOL_PICK'] = $PicksPath }

    $tail = '-Mode Worker -WorkerTask ' + $Task
    if ($OutPath) { $tail = $tail + ' -OutFile "' + $OutPath + '"' }
    if ($PicksPath) { $tail = $tail + ' -PickFile "' + $PicksPath + '"' }
    if ($CheckOnly) { $tail = $tail + ' -CheckOnly' }
    # The health model is built in a worker process, so a render flag that only
    # lives in the window would never reach the code that draws the battery.
    if ($script:RenderSampleLists) { $tail = $tail + ' -RenderSampleLists' }
    if ([int]$script:RenderWear -ge 0) { $tail = $tail + ' -RenderWear ' + [string][int]$script:RenderWear }

    if ($self -and ($self -like '*.exe')) {
        return @{ FileName = $self; Arguments = $tail; Env = $envs; IsExe = $true }
    }
    $argLine = '-NoProfile -ExecutionPolicy Bypass -File "' + $self + '" ' + $tail
    return @{ FileName = 'powershell.exe'; Arguments = $argLine; Env = @{}; IsExe = $false }
}

function Html-Text {
    param([object]$Value)
    if ($null -eq $Value) { return '' }
    $s = [string]$Value
    $s = $s -replace '&', '&amp;'
    $s = $s -replace '<', '&lt;'
    $s = $s -replace '>', '&gt;'
    $s = $s -replace '"', '&quot;'
    return $s
}

function Get-VersionFromTitle {
    param([string]$Text)
    if (-not $Text) { return '' }
    try {
        $m = [regex]::Matches($Text, '\d+(?:\.\d+){1,3}')
        if ($m.Count -gt 0) { return $m[$m.Count - 1].Value }
    } catch { }
    return ''
}

function Get-SizeText {
    param([object]$Bytes)
    $n = 0
    try { $n = [double]$Bytes } catch { $n = 0 }
    if ($n -le 0) { return '' }
    if ($n -ge 1073741824) { return ([math]::Round($n / 1073741824, 2)).ToString() + ' GB' }
    return ([math]::Round($n / 1048576, 0)).ToString() + ' MB'
}

function Get-ResultText {
    param([object]$Code)
    $c = -1
    try { $c = [int]$Code } catch { $c = -1 }
    if ($c -eq 0) { return 'not started' }
    if ($c -eq 1) { return 'in progress' }
    if ($c -eq 2) { return 'succeeded' }
    if ($c -eq 3) { return 'succeeded with warnings' }
    if ($c -eq 4) { return 'failed' }
    if ($c -eq 5) { return 'aborted' }
    return 'code ' + $c
}

function Get-HResultText {
    param([object]$Value)
    $h = 0
    try { $h = [int64]$Value } catch { return '' }
    if ($h -lt 0) { $h = $h + 4294967296 }
    if ($h -eq 0) { return '' }
    return '0x' + $h.ToString('X8')
}

# Every Windows read is described by one of these records, so the screen and the
# log can say what happened instead of showing an empty list with no reason. An
# empty answer is its own kind: it is not a zero, and it is not a success.
$script:ReadState = @{
    signed   = $null
    entities = $null
    present  = $null
    cim      = $null
}

# the background ask that follows an empty device read
$script:DevRetryTimer = $null
$script:DevRetryLeft = 0
$script:DevAsking = $false

function New-ReadState {
    return @{ reached = $false; failed = $false; count = 0; ms = 0; tries = 0; error = ''; code = ''; id = '' }
}

function Set-ReadState {
    # One place that remembers what each Windows query answered.
    param([string]$Key, [hashtable]$State)
    try { $script:ReadState[$Key] = $State } catch { }
}

function Get-ErrorCode {
    # The hex code of a failure. A CIM error usually arrives wrapped, with the
    # CLR's generic 0x80131500 on the outside and the code that means something
    # inside, so both are written down rather than only the outer one.
    param($Err)
    $codes = @()
    try {
        $e = $Err.Exception
        if ($e -and $e.HResult) {
            $h = [int64]$e.HResult
            if ($h -lt 0) { $h = $h + 4294967296 }
            if ($h -ne 0) { $codes = $codes + ('0x' + $h.ToString('X8')) }
        }
        $inner = $null
        if ($e) { $inner = $e.InnerException }
        if ($inner -and $inner.HResult) {
            $h2 = [int64]$inner.HResult
            if ($h2 -lt 0) { $h2 = $h2 + 4294967296 }
            if ($h2 -ne 0) {
                $text = 'inner 0x' + $h2.ToString('X8')
                $codes = $codes + $text
            }
        }
    } catch { }
    return ($codes -join ' / ')
}

function Get-ErrorId {
    # What kind of failure it was, in the words PowerShell already uses for it.
    param($Err)
    $bits = @()
    try { if ($Err.FullyQualifiedErrorId) { $bits = $bits + [string]$Err.FullyQualifiedErrorId } } catch { }
    # the type name always goes in: a thrown exception often has nothing but its
    # own message as an id, and the type is what says it was a wrapper
    try { if ($Err.Exception) { $bits = $bits + [string]$Err.Exception.GetType().Name } } catch { }
    try { if ($Err.CategoryInfo -and $Err.CategoryInfo.Activity) { $bits = $bits + [string]$Err.CategoryInfo.Activity } } catch { }
    return (Get-OneLine ($bits -join ' / '))
}

function Invoke-TimedRead {
    # One shape for every Windows read: it is timed, it is asked again while it
    # comes back empty, and a failure keeps its code and its id. A running
    # machine always has devices, so an empty answer is never a real answer and
    # is retried exactly like a throw. The milliseconds are the point: empty in
    # 12 ms and empty after six seconds are different faults.
    param([scriptblock]$Read, [int]$Attempts = 2, [int[]]$Waits = @(250))
    $st = New-ReadState
    $st['reached'] = $true
    $items = @()
    $n = $Attempts
    if ($n -lt 1) { $n = 1 }
    for ($i = 1; $i -le $n; $i++) {
        $st['tries'] = $i
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $got = $null
        $err = $null
        try { $got = @(& $Read) } catch { $err = $_ }
        $sw.Stop()
        $st['ms'] = [int]$sw.ElapsedMilliseconds
        if ($err) {
            $st['failed'] = $true
            $st['count'] = 0
            $st['error'] = (Get-OneLine ([string]$err.Exception.Message))
            $st['code'] = (Get-ErrorCode $err)
            $st['id'] = (Get-ErrorId $err)
        } else {
            # @($null) is one element, so the empties are dropped by hand
            $real = New-Object System.Collections.ArrayList
            foreach ($g in $got) { if ($null -ne $g) { $null = $real.Add($g) } }
            $items = @($real.ToArray())
            $st['failed'] = $false
            $st['count'] = $items.Count
            $st['error'] = ''
            $st['code'] = ''
            $st['id'] = ''
            if ($items.Count -gt 0) { break }
        }
        if ($i -lt $n) {
            $w = 250
            if ($Waits.Count -ge $i) { $w = [int]$Waits[$i - 1] }
            if ($w -gt 0) { Start-Sleep -Milliseconds $w }
        }
    }
    return @{ state = $st; items = $items }
}

function Format-ReadState {
    # How one read is written in the log: what it answered, how long it took,
    # and how many times it had to be asked.
    param($State)
    if (-not $State) { return 'never reached' }
    if (-not $State['reached']) { return 'never reached' }
    $tries = ''
    if ([int]$State['tries'] -gt 1) { $tries = ' in ' + [string]$State['tries'] + ' tries' }
    if ($State['failed']) {
        $extra = @()
        if ($State['code']) { $extra = $extra + [string]$State['code'] }
        if ($State['id']) { $extra = $extra + [string]$State['id'] }
        $tail = ''
        if ($extra.Count -gt 0) { $tail = ' [' + ($extra -join ', ') + ']' }
        return ('failed after ' + [string]$State['ms'] + ' ms' + $tries + ': ' + [string]$State['error'] + $tail)
    }
    if ([int]$State['count'] -eq 0) { return ('empty after ' + [string]$State['ms'] + ' ms' + $tries) }
    return ('ok ' + [string]$State['count'] + ' in ' + [string]$State['ms'] + ' ms' + $tries)
}

function Get-ReadStateText {
    $parts = @()
    foreach ($k in @('signed', 'entities', 'present', 'cim')) {
        $st = $null
        try { $st = $script:ReadState[$k] } catch { $st = $null }
        $parts = $parts + ($k + '=' + (Format-ReadState $st))
    }
    return ($parts -join '; ')
}

function Get-DeviceVerdict {
    # Which of the four Windows reads explains an empty device list. A read that
    # was never reached comes first, because that is the program stopping early
    # and not Windows refusing; then a read that failed; and only when all four
    # answered is "Windows answered with none" a true sentence.
    foreach ($k in @('present', 'signed', 'entities', 'cim')) {
        $st = $null
        try { $st = $script:ReadState[$k] } catch { $st = $null }
        if (-not $st -or -not $st['reached']) { return @{ kind = 'never'; key = $k; error = ''; code = '' } }
    }
    foreach ($k in @('present', 'signed', 'entities', 'cim')) {
        $st = $script:ReadState[$k]
        if ($st['failed']) { return @{ kind = 'failed'; key = $k; error = [string]$st['error']; code = [string]$st['code'] } }
    }
    return @{ kind = 'empty'; key = ''; error = ''; code = '' }
}

function Get-WmiFailureEvents {
    # Windows writes its own record of a failed WMI operation as event 5858, and
    # that channel is on by default, so a bad run leaves something behind that
    # can be read afterwards. Only read when a device read came back empty or
    # failed: on a healthy run there is nothing to look for. The log is
    # system-wide, so an event in the window may belong to another program; the
    # operation, the query and the time are written down and nothing more.
    param([int]$Minutes = 5)
    $lines = @()
    try {
        $start = (Get-Date).AddMinutes(-$Minutes)
        $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-WMI-Activity/Operational'; Id = 5858; StartTime = $start } -ErrorAction Stop)
        foreach ($e in $ev) {
            if ($lines.Count -ge 5) { break }
            $msg = ''
            try { $msg = (Get-OneLine ([string]$e.Message)) } catch { }
            if ($msg.Length -gt 300) { $msg = $msg.Substring(0, 300) + '...' }
            $when = ''
            try { $when = $e.TimeCreated.ToString('HH:mm:ss') } catch { }
            $lines = $lines + ('wmi activity 5858 at ' + $when + ': ' + $msg)
        }
        if ($lines.Count -eq 0) { $lines = @('wmi activity: no failed operation (5858) in the last ' + [string]$Minutes + ' minutes') }
    } catch {
        $lines = @('wmi activity log could not be read: ' + (Get-OneLine ([string]$_.Exception.Message)))
    }
    return $lines
}

function Get-SystemFacts {
    $osText = 'unknown'
    $maker = ''
    $model = ''
    $ramText = ''
    $biosText = ''
    $biosDate = ''
    $cpuText = ''
    $cpuMaker = ''
    $gpuText = ''
    $gpuDriver = ''
    $serial = ''
    $product = ''
    $boardText = ''

    try {
        $o = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $osText = ([string]$o.Caption).Trim() + ' (version ' + [string]$o.Version + ', build ' + [string]$o.BuildNumber + ')'
    } catch { }

    # this is the same subsystem the device list comes from, so its state is
    # written down even when the machine name falls back to the computer name,
    # and it is asked more than once for the same reason: an answer that never
    # came is not an answer of "no".
    $rCim = Invoke-TimedRead -Read { Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop } -Attempts 2 -Waits @(400)
    Set-ReadState 'cim' $rCim.state
    Log-Line ('machine questions: ' + (Format-ReadState $rCim.state))
    if ($rCim.state['failed']) {
        Warn-Line ('Windows Management would not answer the machine questions: ' + [string]$rCim.state['error'] + ' (' + (Format-ReadState $rCim.state) + ')')
    } elseif ([int]$rCim.state['count'] -gt 0) {
        $cs = @($rCim.items)[0]
        $maker = ([string]$cs.Manufacturer).Trim()
        $model = ([string]$cs.Model).Trim()
        if ($cs.TotalPhysicalMemory) {
            $ramText = ([math]::Round(([double]$cs.TotalPhysicalMemory) / 1073741824, 1)).ToString() + ' GB'
        }
    }

    try {
        $b = Get-CimInstance -ClassName Win32_BIOS -ErrorAction Stop
        $biosText = (([string]$b.Manufacturer).Trim() + ' ' + ([string]$b.SMBIOSBIOSVersion).Trim()).Trim()
        $biosDate = Fmt-Date $b.ReleaseDate
        $serial = (([string]$b.SerialNumber).Trim())
        if ($serial -match '^(to be filled|default string|system serial|none|n/a|0+|unknown)$') { $serial = '' }
    } catch { }

    # The model string Windows reports is often short. Win32_ComputerSystemProduct
    # carries the full marketing name, and Win32_BaseBoard the board, so the vendor
    # page can be matched to this exact machine.
    try {
        $cp = Get-CimInstance -ClassName Win32_ComputerSystemProduct -ErrorAction Stop
        $pv = (([string]$cp.Version).Trim())
        $pn = (([string]$cp.Name).Trim())
        if ($pv -and ($pv -notmatch 'to be filled|default string|system version|^none$')) { $product = $pv }
        elseif ($pn -and ($pn -notmatch 'to be filled|default string|system product name')) { $product = $pn }
    } catch { }

    try {
        $bb = Get-CimInstance -ClassName Win32_BaseBoard -ErrorAction Stop
        $boardText = (([string]$bb.Manufacturer).Trim() + ' ' + ([string]$bb.Product).Trim()).Trim()
    } catch { }

    try {
        $procs = @(Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop)
        if ($procs.Count -gt 0) {
            $cpuText = ([string]$procs[0].Name).Trim()
            $cpuMaker = ([string]$procs[0].Manufacturer).Trim()
        }
    } catch { }

    try {
        $vcs = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop)
        $names = New-Object System.Collections.ArrayList
        $vers = New-Object System.Collections.ArrayList
        foreach ($v in $vcs) {
            $nm = ([string]$v.Name).Trim()
            if (-not $nm) { continue }
            if ($nm -match 'Microsoft Basic Display|Microsoft Remote Display|Microsoft Hyper-V') { continue }
            $null = $names.Add($nm)
            $vv = ([string]$v.DriverVersion).Trim()
            if ($vv) { $null = $vers.Add($nm + ' = ' + $vv) } else { $null = $vers.Add($nm) }
        }
        $gpuText = ($names -join ' | ')
        $gpuDriver = ($vers -join ' | ')
    } catch { }

    $modelExact = $model
    if ($product -and ($product -ne $model)) {
        if ($product.Length -gt $model.Length) { $modelExact = $product } else { $modelExact = $model }
    }

    return [pscustomobject]@{
        OS        = $osText
        Maker     = $maker
        Model     = $model
        ModelExact = $modelExact
        Product   = $product
        Serial    = $serial
        Board     = $boardText
        RAM       = $ramText
        BIOS      = $biosText
        BIOSDate  = $biosDate
        CPU       = $cpuText
        CPUMaker  = $cpuMaker
        GPU       = $gpuText
        GPUDriver = $gpuDriver
        Machine   = $env:COMPUTERNAME
        UserName  = $env:USERNAME
    }
}

function Update-UndoButton {
    # A control that only exists when it can do something cannot crowd a full
    # row, and it tells him the program has something to offer without a
    # right-click. The hint steps aside while the button is there.
    $show = $false
    try { $show = [bool](Get-UndoPlan).ok } catch { $show = $false }
    try { $btnUndo.Visible = $show } catch { }
    try { if ($show) { $lblDevHint.Visible = $false } } catch { }
}

function Update-DeviceScreen {
    # Everything that follows a device read: the list, the counts, the line at
    # the bottom and the empty card. The first read, the background ask and the
    # Ask again button all come through here, so all three say the same thing.
    Fill-DeviceList
    Update-UndoButton
    $items = @()
    try { $items = @($S['Devices']) } catch { $items = @() }
    $prob = 0
    $off = 0
    $unk = 0
    foreach ($d in $items) {
        $kind = 'unknown'
        try { $kind = (Get-DeviceAttention -Status ([string]$d.Status) -Problem $d.Problem) } catch { $kind = 'unknown' }
        if ($kind -eq 'problem') { $prob = $prob + 1 }
        elseif ($kind -eq 'off') { $off = $off + 1 }
        elseif ($kind -eq 'unknown') { $unk = $unk + 1 }
    }
    Log-Line ('devices: ' + [string]$items.Count + ' listed, ' + [string]$prob + ' with a problem, ' + [string]$off + ' turned off, ' + [string]$unk + ' not reporting')
    foreach ($d in $items) {
        if ($d.Status -and $d.Status -ne 'OK') {
            Log-Line ('device problem: ' + [string]$d.Class + ' | ' + [string]$d.Name + ' | status ' + [string]$d.Status + ' | problem ' + [string]$d.Problem + ' | driver ' + [string]$d.Version)
        }
    }
    $S['Busy'] = $false
    if ($items.Count -eq 0) {
        Show-DeviceEmpty
        Log-Line ('devices: the list is empty. ' + (Get-ReadStateText))
    } else {
        Stop-DeviceRetry
        try { $lblDevEmpty.Visible = $false; $btnDevAgain.Visible = $false; $lvDevices.Visible = $true } catch { }
        # the line above already says to press Start scan. The second line stays
        # empty until a scan runs, and then carries the update count.
        $lblSummary.Text = ''
        Set-Ready (T-Fmt 'status.devicesFound' @([string]$items.Count))
    }
}

function Show-DeviceEmpty {
    # A blank screen is not an answer: it says which of the four Windows reads
    # came back empty or failed, in words, and it offers to ask again from here
    # instead of sending him to another tab.
    $v = Get-DeviceVerdict
    $why = (T 'status.whyEmpty')
    $whyShort = $why
    if ($v.kind -eq 'never') {
        $src = (T ('read.' + [string]$v.key))
        $why = (T-Fmt 'status.whyNever' @($src))
        $whyShort = (T-Fmt 'status.whyNeverShort' @($src))
    } elseif ($v.kind -eq 'failed') {
        $src = (T ('read.' + [string]$v.key))
        $why = (T-Fmt 'status.whyFailed' @($src, (Get-OneLine ([string]$v.error))))
        # the strip is one line that has to fit: the error itself is in the card
        # and in the log, and a long message here would be cut off mid-sentence
        $whyShort = (T-Fmt 'status.whyFailedShort' @($src))
    }
    # the conclusion first, in the program's own words, so the first line of the
    # log when this happens again is not four raw reads but what they added up
    # to. The reads themselves follow on the next line.
    $verdict = ('devices: verdict ' + [string]$v.kind)
    if ($v.key) { $verdict = $verdict + ' on the ' + [string]$v.key + ' read' }
    Log-Line ($verdict + '. ' + $why)
    $lead = ''
    if ($v.kind -ne 'empty') { $lead = (T 'dev.notYet') }
    Set-Ready (T-Fmt 'status.noDevices' @($whyShort))
    try { $lblDevSummary.Text = (T 'dev.sumEmpty') } catch { }
    try {
        $lblDevEmpty.Text = ($lead + (T-Fmt 'dev.emptyBody' @($why)))
        $lblDevEmpty.Visible = $true
        $btnDevAgain.Visible = $true
        $lvDevices.Visible = $false
    } catch { }
}

function Start-DeviceRetry {
    # The screen has already said the read has not landed, so the window stays
    # usable while Windows catches up. Six asks, five seconds apart, and then it
    # stops by itself and leaves the card and the button in place.
    if ($script:RenderMode) { return }
    try {
        Stop-DeviceRetry
        $script:DevRetryLeft = 6
        $script:DevRetryTimer = New-Object System.Windows.Forms.Timer
        $script:DevRetryTimer.Interval = 5000
        $script:DevRetryTimer.Add_Tick({ try { On-DeviceRetryTick } catch { } })
        $script:DevRetryTimer.Start()
        Log-Line 'devices: the read did not land, asking again in the background (up to 6 times)'
    } catch {
        Warn-Line ('could not start the background device ask: ' + $_.Exception.Message)
    }
}

function Stop-DeviceRetry {
    try { if ($script:DevRetryTimer) { $script:DevRetryTimer.Stop(); $script:DevRetryTimer.Dispose() } } catch { }
    $script:DevRetryTimer = $null
    $script:DevRetryLeft = 0
}

function On-DeviceRetryTick {
    if ($script:DevRetryLeft -le 0) { Stop-DeviceRetry; return }
    $script:DevRetryLeft = [int]$script:DevRetryLeft - 1
    $left = [int]$script:DevRetryLeft
    $S['Devices'] = Get-Inventory
    $n = 0
    try { $n = [int]@($S['Devices']).Count } catch { $n = 0 }
    if ($n -gt 0) {
        Stop-DeviceRetry
        Update-DeviceScreen
        Log-Line ('devices: the background ask landed, ' + [string]$n + ' devices')
        return
    }
    Log-Line ('devices: background ask ' + [string](6 - $left) + ' of 6 came back empty')
    if ($left -le 0) {
        Stop-DeviceRetry
        Show-DeviceEmpty
        Log-Line ('devices: six background asks and still empty. ' + (Get-ReadStateText))
    }
}

function Get-Inventory {
    # How hard the three device reads try before the screen takes over: two asks
    # with a short wait between them, then the window comes back and the
    # background ask carries on. Holding the window shut for ten seconds was the
    # old answer and it was the wrong one.
    param([int]$DeviceAttempts = 2, [int[]]$DeviceWaits = @(250))
    if ($script:RenderMode -and $script:RenderSampleDevices) {
        # four devices, one of each kind, named as samples. The drawing code is
        # the real one; only the answer is made up, and it says so everywhere.
        Log-Line 'render: the device list is four labelled samples (-RenderSampleDevices), not this machine'
        $stSample = New-ReadState
        $stSample['reached'] = $true
        $stSample['count'] = 4
        Set-ReadState 'present' $stSample
        $samples = @()
        foreach ($spec in @(@('sample.ok', 'OK', 0, '10.0.1.1', 'SAMPLE-OK'),
                            @('sample.problem', 'Error', 10, '10.0.1.2', 'SAMPLE-PROBLEM'),
                            @('sample.off', 'Disabled', 22, '10.0.1.3', 'SAMPLE-OFF'),
                            @('sample.unknown', 'Unknown', 0, '10.0.1.4', 'SAMPLE-UNKNOWN'))) {
            $samples = $samples + [pscustomobject]@{
                Name = (T ([string]$spec[0])); Class = 'Sample'; Status = [string]$spec[1]
                Problem = [int]$spec[2]; Version = [string]$spec[3]; Date = '2026-01-01'
                Provider = 'Sample'; Maker = ''; Inf = ''; InstanceId = [string]$spec[4]
                HardwareId = ''; Vendor = ''; VendorUrl = ''; VendorDirect = $false
            }
        }
        return ,@($samples)
    }

    if ($script:RenderMode -and $script:RenderEmptyDevices) {
        # the empty state is drawn by the same code as always; only the answer
        # is different, so what gets photographed is the real screen
        foreach ($k in @('signed', 'entities', 'present')) {
            $stEmpty = New-ReadState
            $stEmpty['reached'] = $true
            $stEmpty['count'] = 0
            Set-ReadState $k $stEmpty
        }
        Log-Line 'render: the device list was forced empty on purpose (-RenderEmptyDevices)'
        return ,@()
    }

    # All three device reads go through the same helper: timed, asked again
    # while the answer is empty, and a failure that keeps its code and its id.
    $signedMap = @{}
    $rSigned = Invoke-TimedRead -Read { Get-CimInstance -ClassName Win32_PnPSignedDriver -ErrorAction Stop } -Attempts $DeviceAttempts -Waits $DeviceWaits
    Set-ReadState 'signed' $rSigned.state
    $rows = @($rSigned.items)
    foreach ($r in $rows) {
        if ($r.DeviceID) { $signedMap[([string]$r.DeviceID).ToUpperInvariant()] = $r }
    }
    Log-Line ('driver records: ' + (Format-ReadState $rSigned.state))
    if ($rSigned.state['failed']) {
        Warn-Line ('Could not read driver details: ' + [string]$rSigned.state['error'])
    } elseif ([int]$rSigned.state['count'] -eq 0) {
        Warn-Line ('the driver records came back empty, ' + (Format-ReadState $rSigned.state))
    }

    $hwMap = @{}
    $rEnts = Invoke-TimedRead -Read { Get-CimInstance -ClassName Win32_PnPEntity -ErrorAction Stop } -Attempts $DeviceAttempts -Waits $DeviceWaits
    Set-ReadState 'entities' $rEnts.state
    $ents = @($rEnts.items)
    foreach ($e in $ents) {
        if (-not $e.DeviceID) { continue }
        $ids = ''
        if ($e.HardwareID) { $ids = ($e.HardwareID -join '; ') }
        $hwMap[([string]$e.DeviceID).ToUpperInvariant()] = $ids
    }
    Log-Line ('device records: ' + (Format-ReadState $rEnts.state))
    if ($rEnts.state['failed']) { Warn-Line ('Could not read the device records: ' + [string]$rEnts.state['error']) }

    $rPresent = Invoke-TimedRead -Read { Get-PnpDevice -PresentOnly -ErrorAction Stop } -Attempts $DeviceAttempts -Waits $DeviceWaits
    Set-ReadState 'present' $rPresent.state
    $present = @($rPresent.items)
    Log-Line ('present devices: ' + (Format-ReadState $rPresent.state))
    if ($rPresent.state['failed']) { Warn-Line ('Could not list present devices: ' + [string]$rPresent.state['error']) }

    # When any of the three came back empty or failed, the log gets Windows' own
    # record of failed WMI operations from the last few minutes. It is evidence
    # and not a verdict: the channel is system-wide, so an event in the window
    # may belong to another program, and the times are what say which.
    if (-not $script:RenderMode) {
        $trouble = $false
        foreach ($k in @('signed', 'entities', 'present')) {
            $st = $script:ReadState[$k]
            if (-not $st -or $st['failed'] -or [int]$st['count'] -eq 0) { $trouble = $true }
        }
        if ($trouble) { foreach ($wl in (Get-WmiFailureEvents)) { Log-Line $wl } }
    }

    $items = New-Object System.Collections.ArrayList

    if ($present.Count -gt 0) {
        foreach ($d in $present) {
            $iid = ''
            try { $iid = [string]$d.InstanceId } catch { }
            if (-not $iid) { continue }
            $key = $iid.ToUpperInvariant()
            $s = $signedMap[$key]

            $name = ''
            try { if ($d.FriendlyName) { $name = [string]$d.FriendlyName } } catch { }
            if (-not $name -and $s) { $name = [string]$s.DeviceName }
            if (-not $name) { $name = $iid }

            $cls = ''
            try { if ($d.Class) { $cls = [string]$d.Class } } catch { }
            if (-not $cls -and $s) { $cls = [string]$s.DeviceClass }

            $status = ''
            try { $status = [string]$d.Status } catch { }
            $problem = ''
            try {
                $p = $d.PSObject.Properties['Problem']
                if ($p -and $d.Problem) { $problem = [string]$d.Problem }
            } catch { }

            $version = ''
            $drvDate = ''
            $provider = ''
            $inf = ''
            $makerText = ''
            if ($s) {
                $version = [string]$s.DriverVersion
                $drvDate = Fmt-Date $s.DriverDate
                $provider = [string]$s.DriverProviderName
                $inf = [string]$s.InfName
                $makerText = [string]$s.Manufacturer
            }

            $hwid = ''
            if ($hwMap.ContainsKey($key)) { $hwid = [string]$hwMap[$key] }

            $ven = Get-HardwareVendor -Name $name -Ids $hwid -Maker $makerText

            $null = $items.Add([pscustomobject]@{
                Name       = $name
                Class      = $cls
                Status     = $status
                Problem    = $problem
                Version    = $version
                Date       = $drvDate
                Provider   = $provider
                Maker      = $makerText
                Inf        = $inf
                InstanceId = $iid
                HardwareId = $hwid
                Vendor     = [string]$ven['Name']
                VendorUrl  = [string]$ven['Url']
                VendorDirect = [bool]$ven['Direct']
            })
        }
    } else {
        foreach ($k in $signedMap.Keys) {
            $s = $signedMap[$k]
            $null = $items.Add([pscustomobject]@{
                Name       = [string]$s.DeviceName
                Class      = [string]$s.DeviceClass
                Status     = 'unknown'
                Problem    = ''
                Version    = [string]$s.DriverVersion
                Date       = (Fmt-Date $s.DriverDate)
                Provider   = [string]$s.DriverProviderName
                Maker      = [string]$s.Manufacturer
                Inf        = [string]$s.InfName
                InstanceId = [string]$s.DeviceID
                HardwareId = ''
                Vendor     = ''
                VendorUrl  = ''
                VendorDirect = $false
            })
        }
    }

    $sorted = @($items | Sort-Object -Property Class, Name)
    Log-Line ('Devices in inventory: ' + [string]$sorted.Count)
    return ,$sorted
}

function Find-WuDriverUpdates {
    $info = @{ Result = $null; Criteria = ''; Error = ''; Ok = $false }

    $session = $null
    try { $session = New-Object -ComObject Microsoft.Update.Session } catch {
        $info['Error'] = 'Could not open the Windows Update session: ' + $_.Exception.Message
        return $info
    }

    $searcher = $null
    try { $searcher = $session.CreateUpdateSearcher() } catch {
        $info['Error'] = 'Could not create the Windows Update searcher: ' + $_.Exception.Message
        return $info
    }

    try { $searcher.Online = $true } catch { }
    try { $searcher.IncludePotentiallySupersededUpdates = $false } catch { }

    $driverCriteria = "IsInstalled=0 and IsHidden=0 and Type='Driver'"
    $broadCriteria  = "IsInstalled=0 and IsHidden=0"

    # 1. drivers from the Windows Update service
    try {
        try { $searcher.ServerSelection = 2 } catch { }
        $res = $searcher.Search($driverCriteria)
        $info['Result'] = $res
        $info['Criteria'] = $driverCriteria
        $info['Ok'] = $true
        Log-Line ('Windows Update driver search (Windows Update): ' + [string]$res.Updates.Count + ' item(s)')
    } catch {
        $info['Error'] = [string]$_.Exception.Message
        Log-Line ('Windows Update driver search failed on the Windows Update service: ' + $info['Error'])
    }

    # 2. same query through the default (possibly managed) server
    if ($null -eq $info['Result']) {
        try {
            try { $searcher.ServerSelection = 0 } catch { }
            $res = $searcher.Search($driverCriteria)
            $info['Result'] = $res
            $info['Criteria'] = $driverCriteria
            $info['Ok'] = $true
            $info['Error'] = ''
            Log-Line ('Windows Update driver search (default server): ' + [string]$res.Updates.Count + ' item(s)')
        } catch {
            $info['Error'] = [string]$_.Exception.Message
            Log-Line ('Windows Update driver search failed on the default server: ' + $info['Error'])
        }
    }

    # 3. nothing driver-classified came back: look at every pending update and keep the drivers
    $haveAny = $false
    if ($null -ne $info['Result']) {
        try { if ($info['Result'].Updates.Count -gt 0) { $haveAny = $true } } catch { $haveAny = $false }
    }
    if (-not $haveAny) {
        try {
            try { $searcher.ServerSelection = 0 } catch { }
            $res = $searcher.Search($broadCriteria)
            $info['Result'] = $res
            $info['Criteria'] = $broadCriteria
            $info['Ok'] = $true
            Log-Line ('Windows Update broad search: ' + [string]$res.Updates.Count + ' item(s)')
        } catch {
            Log-Line ('Windows Update broad search failed: ' + $_.Exception.Message)
        }
    }

    return $info
}

function Convert-WuUpdates {
    param($Result, [string]$Criteria)

    $out = New-Object System.Collections.ArrayList
    if ($null -eq $Result) { return ,$out }

    $driverOnly = $false
    if ($Criteria -like "*Type='Driver'*") { $driverOnly = $true }

    $count = 0
    try { $count = $Result.Updates.Count } catch { $count = 0 }

    for ($i = 0; $i -lt $count; $i++) {
        $u = $null
        try { $u = $Result.Updates.Item($i) } catch { continue }

        $type = -1
        try { $type = [int]$u.Type } catch { $type = -1 }
        if ($driverOnly) {
            if ($type -eq 1) { continue }
        } else {
            if ($type -ne 2) { continue }
        }

        $row = @{}
        $row['title'] = ''
        $row['provider'] = ''
        $row['class'] = ''
        $row['hwid'] = ''
        $row['maxver'] = ''
        $row['supporturl'] = ''
        $row['sizeBytes'] = 0
        $row['verDate'] = ''
        $row['reboot'] = $false
        $row['com'] = $u

        try { $row['title'] = [string]$u.Title } catch { }
        try { $row['provider'] = [string]$u.DriverProvider } catch { }
        try { $row['class'] = [string]$u.DriverClass } catch { }
        try { $row['hwid'] = [string]$u.DriverHardwareID } catch { }
        try { $row['maxver'] = [string]$u.DriverMaxVersion } catch { }
        try { $row['supporturl'] = [string]$u.SupportUrl } catch { }
        try { $row['sizeBytes'] = [int64]$u.MaxDownloadSize } catch { $row['sizeBytes'] = 0 }
        try { $row['verDate'] = Fmt-Date $u.DriverVerDate } catch { }
        try { $row['reboot'] = [bool]$u.RebootRequired } catch { }

        $null = $out.Add($row)
    }

    return ,$out
}

function Install-OneUpdate {
    param($Session, $Update)

    $rec = @{ title = ''; download = 'not started'; install = 'not started'; hresult = ''; reboot = $false; note = ''; code = -1 }

    if ($null -eq $Update) {
        $rec['install'] = 'failed'
        $rec['note'] = 'The update was not available.'
        return $rec
    }

    try { $rec['title'] = [string]$Update.Title } catch { }
    try { $Update.EulaAccepted = $true } catch { }

    $coll = $null
    try {
        $coll = New-Object -ComObject Microsoft.Update.UpdateColl
        $null = $coll.Add($Update)
    } catch {
        $rec['install'] = 'failed'
        $rec['note'] = 'Could not prepare the update: ' + $_.Exception.Message
        return $rec
    }

    $downloaded = $false
    try { $downloaded = [bool]$Update.IsDownloaded } catch { $downloaded = $false }

    if (-not $downloaded) {
        try {
            $dl = $Session.CreateUpdateDownloader()
            $dl.Updates = $coll
            $res = $dl.Download()
            $rec['download'] = Get-ResultText $res.ResultCode
            $code = -1
            try { $code = [int]$res.ResultCode } catch { $code = -1 }
            if ($code -ne 2 -and $code -ne 3) {
                $rec['install'] = 'skipped'
                $rec['note'] = 'The download did not finish, so nothing was installed for this item.'
                return $rec
            }
        } catch {
            $rec['download'] = 'failed'
            $rec['install'] = 'skipped'
            $rec['note'] = 'Download error: ' + $_.Exception.Message
            return $rec
        }
    } else {
        $rec['download'] = 'already downloaded'
    }

    try {
        $inst = $Session.CreateUpdateInstaller()
        $inst.Updates = $coll
        try { $inst.ForceQuiet = $true } catch { }
        $res = $inst.Install()
        $rec['install'] = Get-ResultText $res.ResultCode
        try { $rec['code'] = [int]$res.ResultCode } catch { $rec['code'] = -1 }
        try { if ([bool]$res.RebootRequired) { $rec['reboot'] = $true } } catch { }
        try {
            $per = $res.GetUpdateResult(0)
            $rec['hresult'] = Get-HResultText $per.HResult
            try { if ([bool]$per.RebootRequired) { $rec['reboot'] = $true } } catch { }
        } catch { }
    } catch {
        $rec['install'] = 'failed'
        $rec['note'] = 'Install error: ' + $_.Exception.Message
    }

    return $rec
}

function Invoke-WorkerSearch {
    $payload = @{ ok = $false; error = ''; criteria = ''; rawCount = 0; items = @() }

    try {
        $found = Find-WuDriverUpdates
        $payload['ok'] = [bool]$found['Ok']
        $payload['error'] = [string]$found['Error']
        $payload['criteria'] = [string]$found['Criteria']
        if ($null -ne $found['Result']) {
            try { $payload['rawCount'] = [int]$found['Result'].Updates.Count } catch { $payload['rawCount'] = 0 }
        }

        $items = Convert-WuUpdates -Result $found['Result'] -Criteria ([string]$found['Criteria'])
        $clean = New-Object System.Collections.ArrayList
        foreach ($it in $items) {
            $c = @{}
            foreach ($k in $it.Keys) {
                if ($k -ne 'com') { $c[$k] = $it[$k] }
            }
            $null = $clean.Add($c)
        }
        $payload['items'] = @($clean)
        Log-Line ('Driver updates offered: ' + [string]$clean.Count)
    } catch {
        $payload['ok'] = $false
        $payload['error'] = [string]$_.Exception.Message
        Log-Line ('Search worker error: ' + $payload['error'])
    }

    $payload['log'] = @($script:LogLines)
    $payload['warn'] = @($script:Warnings)
    return $payload
}

function Invoke-WorkerInstall {
    param([string]$PicksPath)

    $payload = @{ ok = $false; error = ''; results = @(); rebootRequired = $false; backup = $null; blocked = '' }
    $titles = @()
    $skipBackup = $false

    try {
        $raw = [System.IO.File]::ReadAllText($PicksPath, [System.Text.Encoding]::UTF8)
        $data = $raw | ConvertFrom-Json
        $titles = @($data.titles)
        try { $skipBackup = [bool]$data.skipBackup } catch { $skipBackup = $false }
    } catch {
        $payload['error'] = 'Could not read the selection: ' + $_.Exception.Message
        return $payload
    }

    if ($titles.Count -eq 0) {
        $payload['error'] = 'No updates were selected.'
        return $payload
    }

    # Before anything is installed, copy the drivers that are on the PC now.
    # If that copy fails, nothing is installed: the tool stops and the window
    # asks whether to go ahead without a backup.
    if (-not $skipBackup) {
        Log-Line 'backup: copying the current drivers before any install'
        $b = New-DriverBackup
        $payload['backup'] = $b
        if (-not [bool]$b['ok']) {
            $payload['ok'] = $false
            $payload['blocked'] = 'backup'
            $payload['error'] = 'The driver backup did not work, so nothing was installed. ' + [string]$b['error']
            $payload['log'] = @($script:LogLines)
            $payload['warn'] = @($script:Warnings)
            Log-Line 'install stopped: the backup failed, nothing was installed'
            return $payload
        }
    } else {
        Log-Line 'install: running without a backup, as chosen'
    }

    $results = New-Object System.Collections.ArrayList
    $reboot = $false

    try {
        $found = Find-WuDriverUpdates
        if ($null -eq $found['Result']) {
            $payload['error'] = 'Windows Update could not be searched: ' + [string]$found['Error']
            return $payload
        }

        $available = Convert-WuUpdates -Result $found['Result'] -Criteria ([string]$found['Criteria'])
        $session = New-Object -ComObject Microsoft.Update.Session

        foreach ($t in $titles) {
            $want = [string]$t
            $match = $null
            foreach ($u in $available) {
                if ([string]$u['title'] -eq $want) { $match = $u; break }
            }
            if ($null -eq $match) {
                $null = $results.Add(@{ title = $want; download = 'skipped'; install = 'not offered'; hresult = ''; reboot = $false; note = 'Windows Update does not offer this update any more.'; code = -1 })
                continue
            }
            $rec = Install-OneUpdate -Session $session -Update $match['com']
            $null = $results.Add($rec)
            if ([bool]$rec['reboot']) { $reboot = $true }
            $line = 'install: ' + $want + ' -> download ' + [string]$rec['download'] + ', install ' + [string]$rec['install']
            if ([string]$rec['hresult']) { $line = $line + ', code ' + [string]$rec['hresult'] }
            if ([bool]$rec['reboot']) { $line = $line + ', restart needed' }
            if ([string]$rec['note']) { $line = $line + ', note: ' + [string]$rec['note'] }
            Log-Line $line
        }

        $payload['ok'] = $true
    } catch {
        $payload['ok'] = $false
        $payload['error'] = [string]$_.Exception.Message
        Log-Line ('Install worker error: ' + $payload['error'])
    }

    $payload['results'] = @($results)
    $payload['rebootRequired'] = $reboot
    $payload['log'] = @($script:LogLines)
    $payload['warn'] = @($script:Warnings)
    return $payload
}

function Write-WorkerFile {
    param([string]$Path, $Payload)

    $json = $Payload | ConvertTo-Json -Depth 8 -Compress
    $tmp = $Path + '.tmp'
    [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

# =====================================================================
# Backup before install: copy the driver packages that are on this PC,
# try a restore point, and leave a note in the folder on how to go back.
# =====================================================================

function Get-BackupRoot {
    $desktop = ''
    try { $desktop = [Environment]::GetFolderPath('Desktop') } catch { }
    if (-not $desktop -or -not (Test-Path -LiteralPath $desktop)) { $desktop = Get-OutDir }
    return (Join-Path $desktop 'Driver Backups')
}

function Get-FolderInfos {
    param([string]$Path)
    $n = 0
    $bytes = [int64]0
    try {
        $files = @(Get-ChildItem -LiteralPath $Path -Recurse -File -ErrorAction SilentlyContinue)
        foreach ($f in $files) {
            if ($f.Name -like '*.inf') { $n = $n + 1 }
            try { $bytes = $bytes + [int64]$f.Length } catch { }
        }
    } catch { }
    return @{ infs = $n; bytes = $bytes }
}

function Get-OneLine {
    param([object]$Text)
    $s = ''
    if ($null -ne $Text) { $s = [string]$Text }
    $s = $s -replace "`r", ' '
    $s = $s -replace "`n", ' '
    $s = $s -replace '\s+', ' '
    return $s.Trim()
}

function Write-BackupNote {
    param([string]$Folder, $Record)

    $lines = New-Object System.Collections.ArrayList
    $null = $lines.Add((T-Fmt 'note.title' @($ScriptVersion)))
    $null = $lines.Add('')
    $null = $lines.Add((T-Fmt 'note.machine' @([string]$env:COMPUTERNAME)))
    $null = $lines.Add((T-Fmt 'note.taken' @((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))))
    $null = $lines.Add((T-Fmt 'note.method' @([string]$Record['method'])))
    $null = $lines.Add((T-Fmt 'note.packages' @([string]$Record['files'])))
    $null = $lines.Add((T-Fmt 'note.folder' @($Folder)))
    $null = $lines.Add((T-Fmt 'note.restore' @([string]$Record['restorePoint'])))
    $null = $lines.Add('')
    $null = $lines.Add((T 'note.what1'))
    $null = $lines.Add('')
    $null = $lines.Add((T 'note.head'))
    $null = $lines.Add((T 'note.s1'))
    $null = $lines.Add((T 'note.s2'))
    $null = $lines.Add((T 'note.s3'))
    $null = $lines.Add((T 'note.s4'))

    $notePath = Join-Path $Folder 'how-to-restore.txt'
    try {
        [System.IO.File]::WriteAllText($notePath, ($lines -join "`r`n"), (New-Object System.Text.UTF8Encoding($true)))
    } catch { }
}

function New-DriverBackup {
    param([string]$Root = '')

    $rec = @{
        ok           = $false
        folder       = ''
        files        = 0
        size         = [int64]0
        method       = ''
        error        = ''
        restorePoint = (T 'bk.notAttempted')
        restoreName  = ''
        seconds      = 0
    }

    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    if (-not $Root) { $Root = Get-BackupRoot }
    $folder = Join-Path $Root ('driver-backup-' + (Get-Date).ToString('yyyy-MM-dd_HH-mm-ss'))
    $rec['folder'] = $folder

    try {
        $null = New-Item -ItemType Directory -Path $folder -Force -ErrorAction Stop
    } catch {
        $rec['error'] = 'The backup folder could not be created at ' + $folder + '. ' + (Get-OneLine $_.Exception.Message)
        Log-Line ('Backup: folder failed: ' + $_.Exception.Message)
        return $rec
    }

    # --- 1) copy the driver packages that are installed right now -------
    $errors = New-Object System.Collections.ArrayList
    $infs = 0
    $bytes = [int64]0

    $hasExport = $false
    try { $hasExport = [bool](Get-Command -Name 'Export-WindowsDriver' -ErrorAction SilentlyContinue) } catch { $hasExport = $false }

    if ($hasExport) {
        try {
            Log-Line ('Backup: Export-WindowsDriver -> ' + $folder)
            Export-WindowsDriver -Online -Destination $folder -ErrorAction Stop | Out-Null
            $got = Get-FolderInfos $folder
            $infs = [int]$got['infs']
            $bytes = [int64]$got['bytes']
            if ($infs -gt 0) { $rec['method'] = 'Export-WindowsDriver' }
        } catch {
            $null = $errors.Add('Export-WindowsDriver said: ' + (Get-OneLine $_.Exception.Message))
            Log-Line ('Backup: Export-WindowsDriver failed: ' + $_.Exception.Message)
        }
    }

    if ($infs -eq 0) {
        $pnputil = ''
        try { $pnputil = Join-Path $env:SystemRoot 'System32\pnputil.exe' } catch { $pnputil = '' }
        if ($pnputil -and (Test-Path -LiteralPath $pnputil)) {
            try {
                Log-Line ('Backup: pnputil /export-driver -> ' + $folder)
                $out = & $pnputil /export-driver * "$folder" 2>&1
                foreach ($l in @($out)) { if ($l) { Log-Line ('pnputil: ' + [string]$l) } }
                $got = Get-FolderInfos $folder
                $infs = [int]$got['infs']
                $bytes = [int64]$got['bytes']
                if ($infs -gt 0) { $rec['method'] = 'pnputil /export-driver' }
            } catch {
                $null = $errors.Add('pnputil said: ' + (Get-OneLine $_.Exception.Message))
                Log-Line ('Backup: pnputil failed: ' + $_.Exception.Message)
            }
        } else {
            $null = $errors.Add('pnputil.exe was not found in the Windows folder.')
        }
    }

    $rec['files'] = $infs
    $rec['size'] = $bytes

    if ($infs -eq 0) {
        $msg = 'Windows did not copy out any driver package.'
        if ($errors.Count -gt 0) { $msg = $msg + ' ' + ($errors -join ' ') }
        $msg = $msg + ' The most likely cause is that the tool was not running as administrator.'
        $rec['error'] = $msg
        Log-Line ('Backup: nothing was copied. ' + $msg)
        try {
            if (@(Get-ChildItem -LiteralPath $folder -Force -ErrorAction SilentlyContinue).Count -eq 0) {
                Remove-Item -LiteralPath $folder -Force -ErrorAction SilentlyContinue
            }
        } catch { }
        $sw.Stop()
        $rec['seconds'] = [int]$sw.Elapsed.TotalSeconds
        return $rec
    }

    Log-Line ('Backup: ' + [string]$infs + ' driver package(s), ' + (Get-SizeText $bytes) + ' in ' + $folder)

    # --- 2) try a restore point as a second way back --------------------
    # A missing restore point does not fail the backup: the files above are
    # the real backup. It is reported exactly as it happened.
    try {
        $off = $false
        try {
            $v = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore' -Name 'DisableSR' -ErrorAction Stop).DisableSR
            if ([int]$v -eq 1) { $off = $true }
        } catch { $off = $false }

        if ($off) {
            $rec['restorePoint'] = (T 'bk.sysProtOff')
        } else {
            $name = 'PC Care - before driver install ' + (Get-Date).ToString('yyyy-MM-dd HH:mm')
            $before = -1
            try {
                $pts = @(Get-ComputerRestorePoint -ErrorAction Stop)
                foreach ($p in $pts) {
                    $s = -1
                    try { $s = [int]$p.SequenceNumber } catch { $s = -1 }
                    if ($s -gt $before) { $before = $s }
                }
            } catch { $before = -1 }

            $made = $false
            try {
                Checkpoint-Computer -Description $name -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
                $made = $true
            } catch {
                $rec['restorePoint'] = (T-Fmt 'bk.failed' @((Get-OneLine $_.Exception.Message)))
                Log-Line ('Backup: restore point failed: ' + $_.Exception.Message)
            }

            if ($made) {
                $after = -1
                try {
                    $pts2 = @(Get-ComputerRestorePoint -ErrorAction Stop)
                    foreach ($p in $pts2) {
                        $s = -1
                        try { $s = [int]$p.SequenceNumber } catch { $s = -1 }
                        if ($s -gt $after) { $after = $s }
                    }
                } catch { $after = -1 }

                if ($after -gt $before) {
                    $rec['restorePoint'] = (T 'bk.created')
                    $rec['restoreName'] = $name
                    Log-Line ('Backup: restore point created (' + $name + ')')
                } else {
                    $rec['restorePoint'] = (T 'bk.noPoint')
                    Log-Line ('Backup: no new restore point appeared.')
                }
            }
        }
    } catch {
        $rec['restorePoint'] = (T-Fmt 'bk.notAttemptedReason' @((Get-OneLine $_.Exception.Message)))
    }

    # --- 3) a note in the folder so the backup is usable months later ---
    Write-BackupNote -Folder $folder -Record $rec

    $sw.Stop()
    $rec['seconds'] = [int]$sw.Elapsed.TotalSeconds
    $rec['ok'] = $true
    return $rec
}

function New-RestorePoint {
    # One restore point, and the truth about it: made, refused because System
    # Protection is off, or failed with Windows' own words. Never a claim that
    # one exists when none does.
    param([string]$Why = 'PC Care')
    $out = @{ ok = $false; made = $false; line = ''; name = '' }
    $off = $false
    try {
        $v = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore' -Name 'DisableSR' -ErrorAction Stop).DisableSR
        if ([int]$v -eq 1) { $off = $true }
    } catch { $off = $false }
    if ($off) {
        $out['line'] = (T 'bk.sysProtOff')
        Log-Line ('restore point: System Protection is off, so none was made (' + $Why + ')')
        return $out
    }
    $name = 'PC Care - ' + $Why + ' ' + (Get-Date).ToString('yyyy-MM-dd HH:mm')
    $before = -1
    try {
        foreach ($p in @(Get-ComputerRestorePoint -ErrorAction Stop)) {
            $sq = -1
            try { $sq = [int]$p.SequenceNumber } catch { $sq = -1 }
            if ($sq -gt $before) { $before = $sq }
        }
    } catch { $before = -1 }
    try {
        Checkpoint-Computer -Description $name -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
    } catch {
        $out['line'] = (T-Fmt 'bk.failed' @((Get-OneLine $_.Exception.Message)))
        Log-Line ('restore point failed: ' + $_.Exception.Message)
        return $out
    }
    $after = -1
    try {
        foreach ($p in @(Get-ComputerRestorePoint -ErrorAction Stop)) {
            $sq = -1
            try { $sq = [int]$p.SequenceNumber } catch { $sq = -1 }
            if ($sq -gt $after) { $after = $sq }
        }
    } catch { $after = -1 }
    if ($after -gt $before) {
        $out['ok'] = $true
        $out['made'] = $true
        $out['name'] = $name
        $out['line'] = (T 'bk.created')
        Log-Line ('restore point created: ' + $name)
    } else {
        $out['line'] = (T 'bk.noPoint')
        Log-Line 'restore point: Windows accepted the request but no point appeared'
    }
    return $out
}

function Confirm-RestorePointBeforeRepair {
    # A repair may only run on a checkpoint that exists. When one could not be
    # made the question says so in Windows' own words, and the answer that runs
    # the repair anyway is No.
    param([string]$Why)
    if ($script:RenderMode) { return $true }
    $rp = New-RestorePoint -Why $Why
    try { Set-Ready ([string]$rp.line) } catch { }
    if ($rp.ok) { return $true }
    $msg = [string]$rp.line + "`r`n`r`n" + (T 'rp.continueAnyway')
    $ans = 'No'
    try { $ans = ([System.Windows.Forms.MessageBox]::Show($msg, (T 'rp.title'), 'YesNo', 'Question', 'No')).ToString() } catch { $ans = 'No' }
    Log-Line ('repair: no restore point was made, continuing anyway was answered ' + $ans)
    return ($ans -eq 'Yes')
}

function Get-InstallJournalPath {
    $dir = ''
    try { $dir = Get-DataDir } catch { $dir = '' }
    if (-not $dir) { return '' }
    return (Join-Path $dir 'driver-installs.json')
}

function Get-InstallJournal {
    # The record of installs this program made itself. The backup folder holds
    # packages, not a history: nothing in it says which device got which driver,
    # so this file is the only honest source for an undo.
    $path = Get-InstallJournalPath
    if (-not $path) { return @() }
    try {
        if (-not (Test-Path -LiteralPath $path)) { return @() }
        $raw = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
        if (-not $raw.Trim()) { return @() }
        return @($raw | ConvertFrom-Json)
    } catch { return @() }
}

function Add-InstallJournal {
    param($Entries)
    $list = @($Entries)
    if ($list.Count -eq 0) { return }
    $path = Get-InstallJournalPath
    if (-not $path) { return }
    $all = New-Object System.Collections.ArrayList
    foreach ($e in @(Get-InstallJournal)) { if ($null -ne $e) { $null = $all.Add($e) } }
    foreach ($e in $list) { if ($null -ne $e) { $null = $all.Add($e) } }
    while ($all.Count -gt 20) { $all.RemoveAt(0) }
    try {
        $json = ConvertTo-Json -InputObject @($all.ToArray()) -Depth 5
        [System.IO.File]::WriteAllText($path, $json, (New-Object System.Text.UTF8Encoding($false)))
        Log-Line ('install record: ' + [string]$list.Count + ' line(s) written to ' + $path)
    } catch {
        Warn-Line ('the install record could not be written: ' + $_.Exception.Message)
    }
}

function Remove-LastInstallEntry {
    # Once an install has been undone the line is spent: the next undo must not
    # offer to roll back the same change again.
    $path = Get-InstallJournalPath
    if (-not $path) { return }
    $all = @(Get-InstallJournal)
    if ($all.Count -eq 0) { return }
    $keep = @()
    for ($i = 0; $i -lt $all.Count - 1; $i++) { $keep = $keep + $all[$i] }
    try {
        if ($keep.Count -eq 0) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue; return }
        $json = ConvertTo-Json -InputObject @($keep) -Depth 5
        [System.IO.File]::WriteAllText($path, $json, (New-Object System.Text.UTF8Encoding($false)))
    } catch { Warn-Line ('the install record could not be shortened: ' + $_.Exception.Message) }
}

function Find-BackupInf {
    # Both export methods put each package in its own folder named after the INF,
    # so the file is looked for rather than assumed to be at the top.
    param([string]$Folder, [string]$Name)
    if (-not $Folder -or -not $Name) { return '' }
    $direct = Join-Path $Folder $Name
    if (Test-Path -LiteralPath $direct) { return $direct }
    try {
        $hit = Get-ChildItem -LiteralPath $Folder -Filter $Name -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($hit) { return [string]$hit.FullName }
    } catch { }
    return ''
}

function Get-UndoPlan {
    # What an undo would do, or why it cannot. Never a bare "cannot": every
    # refusal names the thing that is missing, so the sentence can be acted on.
    $j = @(Get-InstallJournal)
    if ($j.Count -eq 0) {
        return @{ ok = $false; kind = 'none'; device = ''; line = (T 'undo.none') }
    }
    $last = $j[$j.Count - 1]
    $device = ''
    try { $device = [string]$last.device } catch { $device = '' }
    $folder = ''
    try { $folder = [string]$last.backup } catch { $folder = '' }
    $inf = ''
    try { $inf = [string]$last.inf } catch { $inf = '' }
    $was = ''
    try { $was = [string]$last.was } catch { $was = '' }
    if (-not $folder -or -not (Test-Path -LiteralPath $folder)) {
        return @{ ok = $false; kind = 'missing'; device = $device; line = (T-Fmt 'undo.missingFolder' @($folder)) }
    }
    if (-not $inf) {
        return @{ ok = $false; kind = 'noinf'; device = $device; line = (T-Fmt 'undo.noInf' @($device)) }
    }
    $full = Find-BackupInf -Folder $folder -Name $inf
    if (-not $full) {
        return @{ ok = $false; kind = 'missing'; device = $device; line = (T-Fmt 'undo.missingInf' @($inf, $folder)) }
    }
    $inst = ''
    try { $inst = [string]$last.instance } catch { $inst = '' }
    return @{ ok = $true; kind = 'ok'; device = $device; inf = $full; folder = $folder; was = $was; instance = $inst; line = '' }
}

function Invoke-WorkerBackup {
    $payload = @{ ok = $false; error = ''; backup = $null }

    try {
        $b = New-DriverBackup
        $payload['backup'] = $b
        $payload['ok'] = [bool]$b['ok']
        if (-not [bool]$b['ok']) { $payload['error'] = [string]$b['error'] }
    } catch {
        $payload['ok'] = $false
        $payload['error'] = [string]$_.Exception.Message
        Log-Line ('Backup worker error: ' + $payload['error'])
    }

    $payload['log'] = @($script:LogLines)
    $payload['warn'] = @($script:Warnings)
    return $payload
}

function Get-OemSupport {
    param([string]$Maker)
    $m = ''
    if ($Maker) { $m = $Maker.ToLowerInvariant() }
    if ($m -match 'dell') { return @{ Name = 'Dell'; Url = 'https://www.dell.com/support/home/en-us' } }
    if ($m -match 'hewlett|hp inc|^hp$|hp ') { return @{ Name = 'HP'; Url = 'https://support.hp.com/us-en/drivers' } }
    if ($m -match 'lenovo') { return @{ Name = 'Lenovo'; Url = 'https://pcsupport.lenovo.com/us/en/' } }
    if ($m -match 'asustek|asus') { return @{ Name = 'ASUS'; Url = 'https://www.asus.com/support/download-center/' } }
    if ($m -match 'acer') { return @{ Name = 'Acer'; Url = 'https://www.acer.com/us-en/support/product-support/drivers' } }
    if ($m -match 'micro-star|msi') { return @{ Name = 'MSI'; Url = 'https://www.msi.com/support' } }
    if ($m -match 'microsoft|surface') { return @{ Name = 'Microsoft Surface'; Url = 'https://support.microsoft.com/en-us/surface' } }
    if ($m -match 'samsung') { return @{ Name = 'Samsung'; Url = 'https://www.samsung.com/us/support/downloads/' } }
    if ($m -match 'toshiba|dynabook') { return @{ Name = 'Dynabook'; Url = 'https://support.dynabook.com/' } }
    if ($m -match 'fujitsu') { return @{ Name = 'Fujitsu'; Url = 'https://support.ts.fujitsu.com/' } }
    if ($m -match 'huawei') { return @{ Name = 'Huawei'; Url = 'https://consumer.huawei.com/en/support/' } }
    return $null
}

function Get-HardwareVendor {
    param([string]$Name, [string]$Ids, [string]$Maker)

    $vendor = @{ Name = ''; Url = ''; Direct = $false }

    $text = (([string]$Name) + ' ' + ([string]$Ids) + ' ' + ([string]$Maker)).ToUpperInvariant()
    if (-not $text.Trim()) { return $vendor }

    $codes = New-Object System.Collections.ArrayList
    try {
        $ms = [regex]::Matches($text, '(?:VEN|VID)_([0-9A-F]{4})')
        foreach ($m in $ms) {
            $c = [string]$m.Groups[1].Value
            if (-not $codes.Contains($c)) { $null = $codes.Add($c) }
        }
    } catch { }

    $intel = @{ Name = 'Intel'; Url = 'https://www.intel.com/content/www/us/en/download-center/home.html'; Direct = $true }
    $nvidia = @{ Name = 'NVIDIA'; Url = 'https://www.nvidia.com/en-us/drivers/'; Direct = $true }
    $amd = @{ Name = 'AMD'; Url = 'https://www.amd.com/en/support/download/drivers.html'; Direct = $true }
    $realtek = @{ Name = 'Realtek'; Url = 'https://www.realtek.com/Download/List?cate_id=584'; Direct = $true }

    $table = @{
        '8086' = $intel
        '8087' = $intel
        '10DE' = $nvidia
        '1002' = $amd
        '1022' = $amd
        '10EC' = $realtek
        '0BDA' = $realtek
        '046D' = @{ Name = 'Logitech'; Url = 'https://support.logitech.com/en_us/downloads'; Direct = $true }
        '14E4' = @{ Name = 'Broadcom'; Url = ''; Direct = $false }
        '168C' = @{ Name = 'Qualcomm Atheros'; Url = ''; Direct = $false }
        '14C3' = @{ Name = 'MediaTek'; Url = ''; Direct = $false }
        '045E' = @{ Name = 'Microsoft'; Url = ''; Direct = $false }
        '06CB' = @{ Name = 'Synaptics'; Url = ''; Direct = $false }
        '04F3' = @{ Name = 'ELAN'; Url = ''; Direct = $false }
        '138A' = @{ Name = 'Validity'; Url = ''; Direct = $false }
        '1B21' = @{ Name = 'ASMedia'; Url = ''; Direct = $false }
        '15B7' = @{ Name = 'SanDisk'; Url = ''; Direct = $false }
        '144D' = @{ Name = 'Samsung'; Url = ''; Direct = $false }
        '1C5C' = @{ Name = 'SK hynix'; Url = ''; Direct = $false }
        '1344' = @{ Name = 'Micron'; Url = ''; Direct = $false }
        '1179' = @{ Name = 'Kioxia'; Url = ''; Direct = $false }
        '1AF4' = @{ Name = 'Red Hat (virtual machine)'; Url = ''; Direct = $false }
        '1414' = @{ Name = 'Microsoft (virtual machine)'; Url = ''; Direct = $false }
        '15AD' = @{ Name = 'VMware (virtual machine)'; Url = ''; Direct = $false }
        '80EE' = @{ Name = 'VirtualBox (virtual machine)'; Url = ''; Direct = $false }
    }

    foreach ($c in $codes) {
        if ($table.ContainsKey($c)) {
            $hit = $table[$c]
            $vendor['Name'] = [string]$hit.Name
            $vendor['Url'] = [string]$hit.Url
            $vendor['Direct'] = [bool]$hit.Direct
            return $vendor
        }
    }

    # Four-letter vendor codes (ACPI\VEN_INTC, HID\VEN_SYNA) are not hex ids.
    # These get a vendor name but no link: the driver for such a device comes
    # from the PC maker, not from a download page of its own.
    $codes2 = New-Object System.Collections.ArrayList
    try {
        $ms2 = [regex]::Matches($text, 'VEN_([A-Z]{4})')
        foreach ($m in $ms2) {
            $c = [string]$m.Groups[1].Value
            if (-not $codes2.Contains($c)) { $null = $codes2.Add($c) }
        }
    } catch { }

    $namesOnly = @{
        'INTC' = 'Intel'; 'AMD' = 'AMD'; 'NVDA' = 'NVIDIA'; 'MSFT' = 'Microsoft'; 'PNP' = 'Microsoft'
        'HPQ' = 'HP'; 'LEN' = 'Lenovo'; 'DEL' = 'Dell'; 'ASU' = 'ASUS'; 'ACR' = 'Acer'
        'SYNA' = 'Synaptics'; 'ELAN' = 'ELAN'; 'ALPS' = 'Alps'; 'ATML' = 'Atmel'; 'WCOM' = 'Wacom'
        'ITE' = 'ITE'; 'FTE' = 'FocalTech'; 'GDIX' = 'Goodix'; 'QCOM' = 'Qualcomm'; 'BCM' = 'Broadcom'
    }
    foreach ($c in $codes2) {
        if ($namesOnly.ContainsKey($c)) {
            $vendor['Name'] = [string]$namesOnly[$c]
            return $vendor
        }
    }

    # No vendor id in the hardware ids: fall back to the device name.
    $byName = @(
        @{ Pattern = 'NVIDIA|GEFORCE|QUADRO|RTX|GTX'; Name = 'NVIDIA'; Url = 'https://www.nvidia.com/en-us/drivers/' },
        @{ Pattern = 'REALTEK'; Name = 'Realtek'; Url = 'https://www.realtek.com/Download/List?cate_id=584' },
        @{ Pattern = 'AMD|RADEON|ATI '; Name = 'AMD'; Url = 'https://www.amd.com/en/support/download/drivers.html' },
        @{ Pattern = 'INTEL'; Name = 'Intel'; Url = 'https://www.intel.com/content/www/us/en/download-center/home.html' },
        @{ Pattern = 'QUALCOMM|ATHEROS'; Name = 'Qualcomm Atheros'; Url = '' },
        @{ Pattern = 'BROADCOM'; Name = 'Broadcom'; Url = '' },
        @{ Pattern = 'MEDIATEK'; Name = 'MediaTek'; Url = '' },
        @{ Pattern = 'SYNAPTICS'; Name = 'Synaptics'; Url = '' },
        @{ Pattern = 'ELAN'; Name = 'ELAN'; Url = '' },
        @{ Pattern = 'ALPS'; Name = 'Alps'; Url = '' },
        @{ Pattern = 'LOGITECH'; Name = 'Logitech'; Url = 'https://support.logitech.com/en_us/downloads' },
        @{ Pattern = 'SAMSUNG'; Name = 'Samsung'; Url = '' },
        @{ Pattern = 'KINGSTON'; Name = 'Kingston'; Url = '' },
        @{ Pattern = 'SANDISK|WESTERN DIGITAL|WD'; Name = 'SanDisk / WD'; Url = '' },
        @{ Pattern = 'TOSHIBA|KIOXIA'; Name = 'Kioxia'; Url = '' },
        @{ Pattern = 'SK HYNIX|HYNIX'; Name = 'SK hynix'; Url = '' },
        @{ Pattern = 'MICRON|CRUCIAL'; Name = 'Micron'; Url = '' },
        @{ Pattern = 'ASMEDIA'; Name = 'ASMedia'; Url = '' },
        @{ Pattern = 'WACOM'; Name = 'Wacom'; Url = 'https://www.wacom.com/en-us/support/product-support/drivers' }
    )

    foreach ($p in $byName) {
        if ($text -match $p.Pattern) {
            $vendor['Name'] = [string]$p.Name
            $vendor['Url'] = [string]$p.Url
            $vendor['Direct'] = [bool]($p.Url)
            return $vendor
        }
    }

    return $vendor
}


# =====================================================================
# Device fix engine: read the problem, put it in a family, then take the
# least invasive step that the evidence supports, and check the result.
# The family comes from the documented problem name and from the state of
# the device, so a code this tool has never seen still gets a safe path.
# =====================================================================

function Get-ProblemFamily {
    param(
        [string]$Name,
        [object]$Code,
        [bool]$HasDriver,
        [bool]$Disabled,
        [string]$Status
    )

    $n = ''
    if ($Name) { $n = ([string]$Name).ToUpperInvariant() }

    # 1) From the documented name. Patterns, not a row per code, so a new
    #    code whose name follows the same wording still classifies.
    if ($n) {
        if ($n -match 'DISABLED_BY_POLICY|DRIVER_BLOCKED|UNSIGNED|SIGNATURE|BLOCKED|NOT_SIGNED') { return 'blocked' }
        if ($n -match 'DISABLED') { return 'disabled' }
        if ($n -match 'NEED_RESTART|WILL_BE_REMOVED|REENUMERATION') { return 'reboot' }
        if ($n -match 'PHANTOM|NOT_THERE|NO_SUCH|ABSENT|NOT_PRESENT') { return 'hardware' }
        if ($n -match 'CONFLICT|RESOURCE|ARBITRATOR|IRQ|OUT_OF_MEMORY|TRANSLATION') { return 'resource' }
        if ($n -match 'FAILED_INSTALL|NOT_CONFIGURED|NO_DRIVER|REINSTALL|MISSING_DRIVER') { return 'missing-driver' }
        if ($n -match 'FAILED_START|FAILED_ADD|FAILED_LOAD|FAILED_POST_START|FAILED_DRIVER_ENTRY|NOT_LOADED|NOT_READY|HALTED|SERVICE_KEY') { return 'failed-start' }
        return 'unknown'
    }

    # 2) No name: the documented codes that matter, then the state.
    $c = -1
    try { $c = [int]$Code } catch { $c = -1 }
    if ($c -eq 1 -or $c -eq 18 -or $c -eq 28) { return 'missing-driver' }
    if ($c -eq 10 -or $c -eq 31 -or $c -eq 37 -or $c -eq 39 -or $c -eq 41 -or $c -eq 43) { return 'failed-start' }
    if ($c -eq 12 -or $c -eq 16 -or $c -eq 33 -or $c -eq 34 -or $c -eq 35 -or $c -eq 36) { return 'resource' }
    if ($c -eq 14 -or $c -eq 21) { return 'reboot' }
    if ($c -eq 22 -or $c -eq 29) { return 'disabled' }
    if ($c -eq 24 -or $c -eq 45) { return 'hardware' }
    if ($c -eq 48 -or $c -eq 52) { return 'blocked' }

    # 3) Still nothing: the state of the device decides.
    if ($Disabled) { return 'disabled' }
    if (-not $HasDriver) { return 'missing-driver' }
    if ($Status -and $Status -ne 'OK') { return 'unknown' }
    return 'none'
}

function Get-FamilyMeaning {
    param([string]$Family)

    if ($Family -eq 'missing-driver') { return (T 'fam.missing-driver') }
    if ($Family -eq 'failed-start') { return (T 'fam.failed-start') }
    if ($Family -eq 'disabled') { return (T 'fam.disabled') }
    if ($Family -eq 'blocked') { return (T 'fam.blocked') }
    if ($Family -eq 'reboot') { return (T 'fam.reboot') }
    if ($Family -eq 'resource') { return (T 'fam.resource') }
    if ($Family -eq 'hardware') { return (T 'fam.hardware') }
    if ($Family -eq 'none') { return (T 'fam.none') }
    return (T 'fam.unknown')
}

function Get-ProblemName {
    param([object]$Code)

    $c = -1
    try { $c = [int]$Code } catch { $c = -1 }
    if ($c -eq 1) { return 'CM_PROB_NOT_CONFIGURED' }
    if ($c -eq 10) { return 'CM_PROB_FAILED_START' }
    if ($c -eq 12) { return 'CM_PROB_NORMAL_CONFLICT' }
    if ($c -eq 14) { return 'CM_PROB_NEED_RESTART' }
    if ($c -eq 18) { return 'CM_PROB_REINSTALL' }
    if ($c -eq 21) { return 'CM_PROB_WILL_BE_REMOVED' }
    if ($c -eq 22) { return 'CM_PROB_DISABLED' }
    if ($c -eq 24) { return 'CM_PROB_DEVICE_NOT_THERE' }
    if ($c -eq 28) { return 'CM_PROB_FAILED_INSTALL' }
    if ($c -eq 31) { return 'CM_PROB_FAILED_ADD' }
    if ($c -eq 37) { return 'CM_PROB_FAILED_DRIVER_ENTRY' }
    if ($c -eq 39) { return 'CM_PROB_DRIVER_FAILED_LOAD' }
    if ($c -eq 41) { return 'CM_PROB_DRIVER_NOT_LOADED' }
    if ($c -eq 43) { return 'CM_PROB_FAILED_POST_START' }
    if ($c -eq 45) { return 'CM_PROB_PHANTOM' }
    if ($c -eq 48) { return 'CM_PROB_DRIVER_BLOCKED' }
    if ($c -eq 52) { return 'CM_PROB_UNSIGNED_DRIVER' }
    return ''
}

function Get-InstallButtonState {
    # the one rule that decides whether the install button can be pressed:
    # something ticked, and nothing else. Busy is answered at press time with
    # words, not by greying the button out.
    param([int]$Ticked = 0, [bool]$Busy = $false)
    return @{ enabled = ($Ticked -gt 0); ticked = $Ticked; busy = $Busy }
}

function Get-CheckedAtText {
    # the check writes its time as an ISO stamp; on the card it reads as a clock
    param([string]$Text)
    $v = [string]$Text
    if (-not $v) { return '' }
    try {
        $d = [datetime]::Parse($v, [System.Globalization.CultureInfo]::InvariantCulture)
        return $d.ToString('yyyy-MM-dd HH:mm')
    } catch { }
    return $v
}

function Get-HeaderX {
    # Where a part of the header sits. Mirrored, the same part is measured from
    # the other edge, so nothing can end up off the edge and the two languages
    # are one piece of arithmetic.
    param([int]$HeaderWidth = 980, [int]$Left = 0, [int]$PartWidth = 0, [bool]$Mirror = $false)
    if (-not $Mirror) { return $Left }
    $x = $HeaderWidth - $Left - $PartWidth
    if ($x -lt 0) { $x = 0 }
    return $x
}

function Get-UpdateCheckResult {
    # One answer, in words, from what the background check wrote. Three outcomes
    # and no fourth: this copy is the newest, a newer one exists, or the check
    # did not finish and here is why. A check that failed is never reported as
    # "up to date", because that would be a claim nobody made.
    param($Data, [string]$Current = '')
    $out = @{ state = 'failed'; line = ''; latest = ''; newer = $false; why = '' }
    if (-not $Current) { $Current = [string]$ScriptVersion }

    if ($null -eq $Data) {
        $out['why'] = (T 'upd.badAnswer')
        $out['line'] = (T-Fmt 'upd.checkFailed' @([string]$out['why']))
        return $out
    }

    $ok = $false
    try { $ok = [bool]$Data.ok } catch { $ok = $false }
    $latest = ''
    try { $latest = ([string]$Data.latest).Trim() } catch { $latest = '' }
    $why = ''
    try { $why = ([string]$Data.error).Trim() } catch { $why = '' }

    if (-not $ok -or -not $latest) {
        if (-not $why) { $why = (T 'upd.badAnswer') }
        $out['why'] = $why
        $out['line'] = (T-Fmt 'upd.checkFailed' @($why))
        return $out
    }

    $out['latest'] = $latest
    $clean = ($latest -replace '^[vV]', '')
    $cmp = 0
    try {
        $cmp = [int](Compare-DriverVersion ([string]$Current) $clean)
    } catch {
        $why = [string]$_.Exception.Message
        $out['why'] = $why
        $out['line'] = (T-Fmt 'upd.checkFailed' @($why))
        return $out
    }

    if ($cmp -lt 0) {
        $out['state'] = 'newer'
        $out['newer'] = $true
        $out['line'] = (T-Fmt 'upd.checkNewer' @($latest, [string]$Current))
    } else {
        $out['state'] = 'current'
        $out['line'] = (T-Fmt 'upd.checkCurrent' @($latest, [string]$Current))
    }
    return $out
}

function Get-StatusText {
    # the status words we show are ours, so they follow the language. A word
    # Windows invented that we do not know is left exactly as it came.
    param([string]$Status)
    $v = [string]$Status
    if (-not $v) { return (T 'stv.unknown') }
    if ($v -eq 'OK') { return (T 'stv.ok') }
    if ($v -eq 'Error') { return (T 'stv.error') }
    if ($v -eq 'Degraded') { return (T 'stv.degraded') }
    if ($v -eq 'Disabled') { return (T 'stv.disabled') }
    if ($v -eq 'Unknown') { return (T 'stv.unknown') }
    return $v
}

function Get-DeviceAttention {
    # What kind of state a device is in, in one word, so the headline and the
    # row can never disagree. Only a fault is called a fault: a device that is
    # turned off is a choice, and a device Windows will not report on is an
    # unknown, not a problem.
    param([string]$Status = '', [object]$Problem = 0)
    $code = 0
    try { $code = [int]$Problem } catch { $code = 0 }
    if ($code -eq 22) { return 'off' }
    if ($code -gt 0) { return 'problem' }
    $st = ([string]$Status).Trim()
    if ($st -eq 'Disabled') { return 'off' }
    if ($st -eq 'Error') { return 'problem' }
    if ($st -eq 'Degraded') { return 'problem' }
    if ($st -eq 'OK') { return 'ok' }
    return 'unknown'
}

function Get-DeviceSummaryText {
    # The line under the tabs. Each kind is shown only when it is not zero, so a
    # machine with nothing wrong reads as a count and nothing else, and a
    # device that is not reporting is still a number he can see.
    param($Devices, [int]$Updates = 0)
    $n = 0
    $prob = 0
    $off = 0
    $unk = 0
    try { $n = @($Devices).Count } catch { $n = 0 }
    foreach ($d in @($Devices)) {
        if ($null -eq $d) { continue }
        $kind = 'unknown'
        try { $kind = (Get-DeviceAttention -Status ([string]$d.Status) -Problem $d.Problem) } catch { $kind = 'unknown' }
        if ($kind -eq 'problem') { $prob = $prob + 1 }
        elseif ($kind -eq 'off') { $off = $off + 1 }
        elseif ($kind -eq 'unknown') { $unk = $unk + 1 }
    }
    $parts = @()
    $parts = $parts + (T-Fmt 'dev.sumDevices' @([string]$n))
    if ($prob -gt 0) { $parts = $parts + (T-Fmt 'dev.sumProblem' @([string]$prob)) }
    if ($off -gt 0) { $parts = $parts + (T-Fmt 'dev.sumOff' @([string]$off)) }
    if ($unk -gt 0) { $parts = $parts + (T-Fmt 'dev.sumUnknown' @([string]$unk)) }
    $parts = $parts + (T-Fmt 'dev.sumUpdates' @([string]$Updates))
    return ($parts -join '  ·  ')
}

function Get-ProblemPlain {
    param([object]$Code)
    $c = -1
    try { $c = [int]$Code } catch { $c = -1 }
    if ($c -eq 1) { return (T 'pb.1') }
    if ($c -eq 10) { return (T 'pb.10') }
    if ($c -eq 12) { return (T 'pb.12') }
    if ($c -eq 14) { return (T 'pb.14') }
    if ($c -eq 18) { return (T 'pb.18') }
    if ($c -eq 21) { return (T 'pb.21') }
    if ($c -eq 22) { return (T 'pb.22') }
    if ($c -eq 24) { return (T 'pb.24') }
    if ($c -eq 28) { return (T 'pb.28') }
    if ($c -eq 31) { return (T 'pb.31') }
    if ($c -eq 37) { return (T 'pb.37') }
    if ($c -eq 39) { return (T 'pb.39') }
    if ($c -eq 41) { return (T 'pb.41') }
    if ($c -eq 43) { return (T 'pb.43') }
    if ($c -eq 45) { return (T 'pb.45') }
    if ($c -eq 48) { return (T 'pb.48') }
    if ($c -eq 52) { return (T 'pb.52') }
    return ''
}

function Get-DeviceState {
    param([string]$InstanceId)

    $st = @{
        InstanceId = $InstanceId
        Name       = ''
        Class      = ''
        Status     = 'unknown'
        Code       = -1
        CodeText   = ''
        ProblemName = ''
        HasDriver  = $false
        Version    = ''
        Date       = ''
        Provider   = ''
        Inf        = ''
        Disabled   = $false
        Present    = $false
    }

    try {
        $d = Get-PnpDevice -InstanceId $InstanceId -ErrorAction Stop
        if ($d) {
            $st['Name'] = [string]$d.FriendlyName
            $st['Class'] = [string]$d.Class
            $st['Status'] = [string]$d.Status
            $st['Present'] = [bool]$d.Present
            $p = 0
            try { $p = [int]$d.Problem } catch { $p = 0 }
            if ($p -gt 0) { $st['Code'] = $p }
        }
    } catch { }

    try {
        $s = Get-CimInstance -ClassName Win32_PnPSignedDriver -ErrorAction Stop |
             Where-Object { ([string]$_.DeviceID) -eq $InstanceId } | Select-Object -First 1
        if ($s) {
            $st['HasDriver'] = $true
            $st['Version'] = [string]$s.DriverVersion
            $st['Date'] = Fmt-Date $s.DriverDate
            $st['Provider'] = [string]$s.DriverProviderName
            $st['Inf'] = [string]$s.InfName
        }
    } catch { }

    if (-not $st['HasDriver']) {
        try {
            $e = Get-CimInstance -ClassName Win32_PnPEntity -ErrorAction Stop |
                 Where-Object { ([string]$_.DeviceID) -eq $InstanceId } | Select-Object -First 1
            if ($e) {
                $st['Name'] = [string]$e.Name
                $st['Class'] = [string]$e.PNPClass
                if ([int]$e.ConfigManagerErrorCode -gt 0) { $st['Code'] = [int]$e.ConfigManagerErrorCode }
            }
        } catch { }
    }

    if ($st['Code'] -ge 0) {
        $st['ProblemName'] = Get-ProblemName $st['Code']
        $st['CodeText'] = 'code ' + [string]$st['Code']
        $plain = ''
        try { $plain = Get-ProblemPlain $st['Code'] } catch { $plain = '' }
        $suffix = ''
        try { $suffix = (T-Fmt 'dev.codeSuffix' @([string]$st['Code'])) } catch { $suffix = '' }
        if ($plain) { $st['CodeText'] = $plain + $suffix }
        elseif ($st['ProblemName']) { $st['CodeText'] = [string]$st['ProblemName'] + $suffix }
    }

    # A disabled device reports status Error with code 22 and still has a driver.
    if ($st['Code'] -eq 22 -or $st['Code'] -eq 29) { $st['Disabled'] = $true }
    if ($st['Status'] -eq 'Disabled') { $st['Disabled'] = $true }

    return $st
}

function Convert-VersionToParts {
    param([string]$Text)
    $parts = New-Object System.Collections.ArrayList
    if (-not $Text) { return ,$parts }
    foreach ($p in ([string]$Text -split '[.,]')) {
        $n = 0
        if ([int]::TryParse($p.Trim(), [ref]$n)) { $null = $parts.Add($n) } else { $null = $parts.Add(0) }
    }
    return ,$parts
}

function Compare-DriverVersion {
    param([string]$Left, [string]$Right)
    # returns 1 when Left is newer, -1 when older, 0 when equal
    $a = Convert-VersionToParts $Left
    $b = Convert-VersionToParts $Right
    $n = [math]::Max($a.Count, $b.Count)
    for ($i = 0; $i -lt $n; $i++) {
        $x = 0; $y = 0
        if ($i -lt $a.Count) { $x = $a[$i] }
        if ($i -lt $b.Count) { $y = $b[$i] }
        if ($x -gt $y) { return 1 }
        if ($x -lt $y) { return -1 }
    }
    return 0
}

function Find-StoreDriver {
    param([string]$HardwareId, [string]$CurrentVersion)

    $found = $null
    if (-not $HardwareId) { return $found }

    $ids = @()
    foreach ($x in ($HardwareId -split ';')) {
        $t = ([string]$x).Trim().ToUpperInvariant()
        if ($t) { $ids = $ids + $t }
    }
    if ($ids.Count -eq 0) { return $found }

    $infDir = ''
    try { $infDir = Join-Path $env:SystemRoot 'INF' } catch { $infDir = '' }
    if (-not $infDir -or -not (Test-Path -LiteralPath $infDir)) { return $found }

    $files = @()
    try { $files = @(Get-ChildItem -LiteralPath $infDir -Filter 'oem*.inf' -File -ErrorAction SilentlyContinue) } catch { $files = @() }

    foreach ($f in $files) {
        $text = ''
        try { $text = [System.IO.File]::ReadAllText($f.FullName) } catch { continue }
        if (-not $text) { continue }
        $up = $text.ToUpperInvariant()

        $match = $false
        foreach ($id in $ids) {
            if ($up.Contains($id)) { $match = $true; break }
        }
        if (-not $match) { continue }

        $ver = ''
        try {
            $m = [regex]::Match($text, 'DriverVer\s*=\s*[^,\r\n]+,\s*([0-9][0-9A-Za-z\.\-]*)')
            if ($m.Success) { $ver = [string]$m.Groups[1].Value }
        } catch { }
        if (-not $ver) { continue }

        $better = $true
        if ($CurrentVersion) {
            $better = ((Compare-DriverVersion $ver $CurrentVersion) -gt 0)
        }
        if (-not $better) { continue }

        $provider = ''
        try {
            $pm = [regex]::Match($text, '(?im)^\s*Provider\s*=\s*(.+)$')
            if ($pm.Success) { $provider = ([string]$pm.Groups[1].Value).Trim() }
        } catch { }
        if ($provider -match '^%.+%$') {
            $key = $provider.Trim('%')
            try {
                $sm = [regex]::Match($text, '(?im)^\s*' + [regex]::Escape($key) + '\s*=\s*(.+)$')
                if ($sm.Success) { $provider = ([string]$sm.Groups[1].Value).Trim() }
            } catch { }
        }
        if ($provider -match '^%') { $provider = '' }

        if ($null -eq $found) {
            $found = @{ Inf = $f.Name; Path = $f.FullName; Version = $ver; Provider = $provider }
        } elseif ((Compare-DriverVersion $ver ([string]$found['Version'])) -gt 0) {
            $found = @{ Inf = $f.Name; Path = $f.FullName; Version = $ver; Provider = $provider }
        }
    }

    return $found
}

function Test-RiskyDevice {
    param([string]$Class)

    $c = ''
    if ($Class) { $c = ([string]$Class).ToLowerInvariant() }
    if ($c -eq 'display') { return $true }
    if ($c -eq 'net') { return $true }
    if ($c -eq 'hdc' -or $c -eq 'scsiadapter' -or $c -eq 'volume' -or $c -eq 'diskdrive') { return $true }
    if ($c -eq 'keyboard' -or $c -eq 'mouse') { return $true }
    if ($c -eq 'system') { return $false }
    return $false
}

function Get-FixPlan {
    param($Device, $State, $WuUpdate, $StoreDriver)

    $steps = New-Object System.Collections.ArrayList
    $family = [string]$State['Family']
    $risky = Test-RiskyDevice ([string]$State['Class'])

    $add = {
        param($Action, $Label, $Why)
        $null = $steps.Add(@{ Action = [string]$Action; Label = [string]$Label; Why = [string]$Why; Risky = $risky })
    }

    if ($family -eq 'disabled') {
        # A device he turned off is not a fault, and turning it back on is not a
        # fix: it is undoing his decision. The plan explains and does nothing, so
        # the single fix and the bulk fix both refuse it the same way.
        $null = $add.Invoke('none', (T 'plan.offPurpose.label'), (T 'plan.offPurpose.why'))
    } elseif ($family -eq 'missing-driver') {
        if ($WuUpdate) { $null = $add.Invoke('wuinstall', (T-Fmt 'plan.wu.label' @([string]$WuUpdate.Version)), (T 'plan.wu.why')) }
        if ($StoreDriver) { $null = $add.Invoke('storeinstall', (T-Fmt 'plan.store.label' @([string]$StoreDriver['Version'])), (T 'plan.store.why')) }
        $null = $add.Invoke('restart', (T 'plan.restart.label'), (T 'plan.restart.why3'))
    } elseif ($family -eq 'failed-start') {
        $null = $add.Invoke('restart', (T 'plan.restart.label'), (T 'plan.restart.why'))
        if ($StoreDriver) { $null = $add.Invoke('storeinstall', (T-Fmt 'plan.store.label2' @([string]$StoreDriver['Version'])), (T 'plan.store.why2')) }
        if ($WuUpdate) { $null = $add.Invoke('wuinstall', (T-Fmt 'plan.wu.label' @([string]$WuUpdate.Version)), (T 'plan.wu.why')) }
    } elseif ($family -eq 'reboot') {
        $null = $add.Invoke('none', (T 'plan.reboot.label'), (T 'plan.reboot.why'))
    } elseif ($family -eq 'hardware') {
        # Windows cannot see it, so there is nothing on this PC to repair
        $null = $add.Invoke('none', (T 'plan.notThere.label'), (T 'plan.notThere.why'))
    } elseif ($family -eq 'resource' -or $family -eq 'blocked') {
        $null = $add.Invoke('none', (T 'plan.explain.label'), (T 'plan.explain.why'))
    } else {
        $null = $add.Invoke('restart', (T 'plan.restart.label'), (T 'plan.restart.why4'))
    }

    return ,$steps
}

function Invoke-FixAction {
    param([string]$Action, [string]$InstanceId, [string]$InfPath)

    $rec = @{ ok = $false; action = $Action; detail = ''; command = ''; needsAdmin = $true }

    if (-not $InstanceId) {
        $rec['detail'] = 'The device was not named.'
        return $rec
    }

    $pnputil = ''
    try { $pnputil = Join-Path $env:SystemRoot 'System32\pnputil.exe' } catch { $pnputil = '' }

    if ($Action -eq 'restart') {
        $rec['command'] = 'pnputil /restart-device "' + $InstanceId + '"'
        if ($pnputil -and (Test-Path -LiteralPath $pnputil)) {
            try {
                $out = & $pnputil /restart-device "$InstanceId" 2>&1
                $txt = (@($out) -join ' ').Trim()
                $rec['detail'] = $txt
                $rec['ok'] = ($LASTEXITCODE -eq 0)
            } catch { $rec['detail'] = (Get-OneLine $_.Exception.Message) }
        }
        if (-not $rec['ok']) {
            $rec['command'] = 'Disable-PnpDevice then Enable-PnpDevice'
            try {
                Disable-PnpDevice -InstanceId $InstanceId -Confirm:$false -ErrorAction Stop
                Enable-PnpDevice -InstanceId $InstanceId -Confirm:$false -ErrorAction Stop
                $rec['ok'] = $true
                $rec['detail'] = 'restarted with the built-in device cmdlets'
            } catch { if (-not $rec['detail']) { $rec['detail'] = (Get-OneLine $_.Exception.Message) } }
        }
        return $rec
    }

    if ($Action -eq 'enable') {
        $rec['command'] = 'pnputil /enable-device "' + $InstanceId + '"'
        if ($pnputil -and (Test-Path -LiteralPath $pnputil)) {
            try {
                $out = & $pnputil /enable-device "$InstanceId" 2>&1
                $rec['detail'] = (@($out) -join ' ').Trim()
                $rec['ok'] = ($LASTEXITCODE -eq 0)
            } catch { $rec['detail'] = (Get-OneLine $_.Exception.Message) }
        }
        if (-not $rec['ok']) {
            $rec['command'] = 'Enable-PnpDevice'
            try {
                Enable-PnpDevice -InstanceId $InstanceId -Confirm:$false -ErrorAction Stop
                $rec['ok'] = $true
                $rec['detail'] = 'enabled with the built-in device cmdlets'
            } catch { if (-not $rec['detail']) { $rec['detail'] = (Get-OneLine $_.Exception.Message) } }
        }
        return $rec
    }

    if ($Action -eq 'scan') {
        $rec['command'] = 'pnputil /scan-devices'
        if ($pnputil -and (Test-Path -LiteralPath $pnputil)) {
            try {
                $out = & $pnputil /scan-devices 2>&1
                $rec['detail'] = (@($out) -join ' ').Trim()
                $rec['ok'] = ($LASTEXITCODE -eq 0)
            } catch { $rec['detail'] = (Get-OneLine $_.Exception.Message) }
        }
        return $rec
    }

    if ($Action -eq 'storeinstall') {
        if (-not $InfPath) {
            $rec['detail'] = 'No driver package was named.'
            return $rec
        }
        $rec['command'] = 'pnputil /add-driver "' + $InfPath + '" /install'
        if ($pnputil -and (Test-Path -LiteralPath $pnputil)) {
            try {
                $out = & $pnputil /add-driver "$InfPath" /install 2>&1
                $rec['detail'] = (@($out) -join ' ').Trim()
                $rec['ok'] = ($LASTEXITCODE -eq 0)
            } catch { $rec['detail'] = (Get-OneLine $_.Exception.Message) }
        }
        return $rec
    }

    $rec['detail'] = 'This step is done in the window, not in the background.'
    $rec['needsAdmin'] = $false
    $rec['ok'] = $false
    return $rec
}

function Invoke-WorkerDeviceFix {
    param([string]$PickPath)

    $payload = @{ ok = $false; error = ''; result = $null; results = @() }

    try {
        $raw = [System.IO.File]::ReadAllText($PickPath, [System.Text.Encoding]::UTF8)
        $data = $raw | ConvertFrom-Json
        $list = New-Object System.Collections.ArrayList
        if ($data.items) {
            foreach ($it in @($data.items)) { $null = $list.Add($it) }
        } else {
            $null = $list.Add($data)
        }

        $all = New-Object System.Collections.ArrayList
        $anyFail = $false
        foreach ($item in $list) {
            $action = [string]$item.action
            $instanceId = [string]$item.instanceId
            $infPath = [string]$item.infPath
            Log-Line ('device fix: ' + $action + ' on ' + $instanceId)
            $r = Invoke-FixAction -Action $action -InstanceId $instanceId -InfPath $infPath
            $r['instanceId'] = $instanceId
            $null = $all.Add($r)
            if (-not $r['ok']) { $anyFail = $true }
            Log-Line ('device fix result: ' + $action + ' ok=' + [string]([bool]$r['ok']) + ' ' + [string]$r['detail'])
        }

        $payload['results'] = @($all)
        if ($all.Count -eq 1) { $payload['result'] = $all[0] }
        $payload['ok'] = (-not $anyFail)
        if ($anyFail) { $payload['error'] = 'At least one step reported a problem.' }
    } catch {
        $payload['ok'] = $false
        $payload['error'] = [string]$_.Exception.Message
        Log-Line ('device fix error: ' + $payload['error'])
    }

    $payload['log'] = @($script:LogLines)
    $payload['warn'] = @($script:Warnings)
    return $payload
}


# =====================================================================
# Maintenance: system file repair and temporary files.
# Nothing here runs by itself. Every step is a button, a confirmation
# and, where it matters, an exit code explained in plain words.
# =====================================================================
function Write-TaskLine {
    param([string]$Path, [string]$Text)
    if (-not $Path) { return }
    try {
        $line = (Get-Date).ToString('HH:mm:ss') + '  ' + $Text + "`r`n"
        [System.IO.File]::AppendAllText($Path, $line, (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
}

function Get-ExitMeaning {
    param([string]$Step, [int]$Code)
    if ($Step -eq 'chkdsk') {
        if ($Code -eq 0) { return (T 'code.chkdsk.0') }
        if ($Code -eq 1) { return (T 'code.chkdsk.1') }
        if ($Code -eq 2) { return (T 'code.chkdsk.2') }
        if ($Code -eq 3) { return (T 'code.chkdsk.3') }
        return (T 'code.dism.other')
    }
    if ($Step -eq 'dism') {
        if ($Code -eq 0) { return (T 'code.dism.0') }
        if ($Code -eq 3010) { return (T 'code.dism.3010') }
        return (T 'code.dism.other')
    }
    if ($Step -eq 'sfc') {
        if ($Code -eq 0) { return (T 'code.sfc.0') }
        if ($Code -eq 1) { return (T 'code.sfc.1') }
        if ($Code -eq 2) { return (T 'code.sfc.2') }
        if ($Code -eq 3) { return (T 'code.sfc.3') }
        return (T 'code.sfc.other')
    }
    return ''
}

function Get-CleanupLabelKey {
    param([string]$Id)
    if ($Id -eq 'user-temp') { return 'temp.user' }
    if ($Id -eq 'windows-temp') { return 'temp.windows' }
    if ($Id -eq 'wu-download') { return 'temp.wu' }
    if ($Id -eq 'prefetch') { return 'temp.prefetch' }
    if ($Id -eq 'delivery-optimization') { return 'temp.do' }
    return ''
}

function Get-CleanupCatalog {
    # A fixed list. Nothing outside it is ever touched.
    $items = New-Object System.Collections.ArrayList
    $add = {
        param([string]$Id, [string]$LabelKey, [string]$Path, [bool]$On)
        if (-not $Path) { return }
        $null = $items.Add(@{ id = $Id; label = (T $LabelKey); path = $Path; on = $On })
    }
    $userTemp = [string]$env:TEMP
    if (-not $userTemp) { try { $userTemp = [System.IO.Path]::GetTempPath() } catch { $userTemp = '' } }
    $null = $add.Invoke('user-temp', 'temp.user', $userTemp, $true)
    $winRoot = [string]$env:SystemRoot
    if (-not $winRoot) { try { $winRoot = Join-Path ([string]$env:SystemDrive) 'Windows' } catch { $winRoot = '' } }
    $winTemp = ''
    try { $winTemp = Join-Path $winRoot 'Temp' } catch { $winTemp = '' }
    $null = $add.Invoke('windows-temp', 'temp.windows', $winTemp, $true)
    $wu = ''
    try { $wu = Join-Path $winRoot 'SoftwareDistribution\Download' } catch { $wu = '' }
    $null = $add.Invoke('wu-download', 'temp.wu', $wu, $false)
    $pf = ''
    try { $pf = Join-Path $winRoot 'Prefetch' } catch { $pf = '' }
    $null = $add.Invoke('prefetch', 'temp.prefetch', $pf, $false)
    $do = ''
    try { $do = Join-Path $winRoot 'ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache' } catch { $do = '' }
    $null = $add.Invoke('delivery-optimization', 'temp.do', $do, $false)
    return ,$items
}

function Measure-CleanupFolder {
    param([string]$Path, [int]$MaxFiles = 60000, [int]$MaxSeconds = 4)

    $rec = @{ exists = $false; files = 0; bytes = [int64]0; capped = $false }
    if (-not $Path) { return $rec }
    try { if (-not (Test-Path -LiteralPath $Path)) { return $rec } } catch { return $rec }
    $rec.exists = $true
    $started = Get-Date
    try {
        $stack = New-Object System.Collections.Stack
        $stack.Push($Path)
        while ($stack.Count -gt 0) {
            $dir = [string]$stack.Pop()
            if (((Get-Date) - $started).TotalSeconds -gt $MaxSeconds) { $rec.capped = $true; break }
            if ($rec.files -ge $MaxFiles) { $rec.capped = $true; break }
            $files = @()
            try { $files = @(Get-ChildItem -LiteralPath $dir -Force -File -ErrorAction SilentlyContinue) } catch { $files = @() }
            foreach ($f in $files) {
                $rec.files = $rec.files + 1
                try { $rec.bytes = $rec.bytes + [int64]$f.Length } catch { }
                if ($rec.files -ge $MaxFiles) { break }
            }
            $dirs = @()
            try { $dirs = @(Get-ChildItem -LiteralPath $dir -Force -Directory -ErrorAction SilentlyContinue) } catch { $dirs = @() }
            foreach ($d in $dirs) {
                # never follow a link out of the folder
                try { if ($d.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { continue } } catch { continue }
                $stack.Push($d.FullName)
            }
        }
    } catch { }
    return $rec
}

function Remove-CleanupFolder {
    param([string]$Path)

    $res = @{ files = 0; freed = [int64]0; skipped = 0; error = '' }
    if (-not $Path) { return $res }
    try { if (-not (Test-Path -LiteralPath $Path)) { return $res } } catch { return $res }
    try {
        $stack = New-Object System.Collections.Stack
        $stack.Push($Path)
        $dirs = New-Object System.Collections.ArrayList
        while ($stack.Count -gt 0) {
            $dir = [string]$stack.Pop()
            $files = @()
            try { $files = @(Get-ChildItem -LiteralPath $dir -Force -File -ErrorAction SilentlyContinue) } catch { $files = @() }
            foreach ($f in $files) {
                try {
                    $len = [int64]$f.Length
                    Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop
                    $res.files = $res.files + 1
                    $res.freed = $res.freed + $len
                } catch {
                    $res.skipped = $res.skipped + 1
                }
            }
            $sub = @()
            try { $sub = @(Get-ChildItem -LiteralPath $dir -Force -Directory -ErrorAction SilentlyContinue) } catch { $sub = @() }
            foreach ($d in $sub) {
                try { if ($d.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { continue } } catch { continue }
                $stack.Push($d.FullName)
                $null = $dirs.Add($d.FullName)
            }
        }
        # remove folders that ended up empty, deepest first, never the root
        $sorted = @($dirs | Sort-Object -Property @{ Expression = { $_.Length }; Descending = $true })
        foreach ($d in $sorted) {
            try {
                if (@(Get-ChildItem -LiteralPath $d -Force -ErrorAction SilentlyContinue).Count -eq 0) {
                    Remove-Item -LiteralPath $d -Force -ErrorAction SilentlyContinue
                }
            } catch { }
        }
    } catch {
        $res.error = [string]$_.Exception.Message
    }
    return $res
}

function Invoke-WorkerCleanupScan {
    Initialize-Language
    $items = Get-CleanupCatalog
    $out = New-Object System.Collections.ArrayList
    $total = [int64]0
    foreach ($it in $items) {
        $m = Measure-CleanupFolder -Path ([string]$it.path)
        $total = $total + [int64]$m.bytes
        $null = $out.Add(@{
            id = [string]$it.id
            label = [string]$it.label
            path = [string]$it.path
            on = [bool]$it.on
            exists = [bool]$m.exists
            files = [int]$m.files
            bytes = [int64]$m.bytes
            capped = [bool]$m.capped
        })
    }
    return @{ ok = $true; items = $out; totalBytes = $total }
}

function Invoke-WorkerCleanupRun {
    param([string]$PickPath)

    Initialize-Language
    $ids = @()
    try {
        if ($PickPath -and (Test-Path -LiteralPath $PickPath)) {
            $raw = [System.IO.File]::ReadAllText($PickPath)
            if ($raw) {
                $obj = $raw | ConvertFrom-Json
                $ids = @($obj.ids)
            }
        }
    } catch { $ids = @() }

    $catalog = Get-CleanupCatalog
    $results = New-Object System.Collections.ArrayList
    $files = 0
    $freed = [int64]0
    $skipped = 0
    foreach ($it in $catalog) {
        if (-not ($ids -contains [string]$it.id)) { continue }
        $r = Remove-CleanupFolder -Path ([string]$it.path)
        $files = $files + [int]$r.files
        $freed = $freed + [int64]$r.freed
        $skipped = $skipped + [int]$r.skipped
        $null = $results.Add(@{ id = [string]$it.id; label = [string]$it.label; files = [int]$r.files; freed = [int64]$r.freed; skipped = [int]$r.skipped; error = [string]$r.error })
    }
    return @{ ok = $true; files = $files; freed = $freed; skipped = $skipped; items = $results }
}

function Invoke-WorkerRepair {
    param([string]$PickPath, [string]$LogPath = '')

    Initialize-Language
    $scanDisk = $false
    try {
        if ($PickPath -and (Test-Path -LiteralPath $PickPath)) {
            $raw = [System.IO.File]::ReadAllText($PickPath)
            if ($raw) { $obj = $raw | ConvertFrom-Json; $scanDisk = [bool]$obj.scanDisk }
        }
    } catch { $scanDisk = $false }

    $steps = New-Object System.Collections.ArrayList
    $runStep = {
        param([string]$Id, [string]$Exe, [string[]]$ArgList, [int]$TimeoutSeconds)

        $rec = @{ id = $Id; command = ($Exe + ' ' + ($ArgList -join ' ')); code = -1; ok = $false; seconds = 0; meaning = '' }
        Write-TaskLine -Path $LogPath -Text ('> ' + $rec.command)
        $started = Get-Date
        try {
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $Exe
            $psi.Arguments = ($ArgList -join ' ')
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $proc = [System.Diagnostics.Process]::Start($psi)
            $stdout = $proc.StandardOutput.ReadToEndAsync()
            $stderr = $proc.StandardError.ReadToEndAsync()
            $finished = $proc.WaitForExit($TimeoutSeconds * 1000)
            if (-not $finished) {
                try { $proc.Kill() } catch { }
                Write-TaskLine -Path $LogPath -Text ('  stopped after ' + [string]$TimeoutSeconds + ' seconds')
            } else {
                try { $proc.WaitForExit() } catch { }
            }
            try { $rec.code = [int]$proc.ExitCode } catch { $rec.code = -1 }
            $outText = ''
            try { $outText = [string]$stdout.Result } catch { $outText = '' }
            $errText = ''
            try { $errText = [string]$stderr.Result } catch { $errText = '' }
            foreach ($line in @(($outText + "`r`n" + $errText) -split "`r?`n")) {
                $t = ([string]$line).Trim()
                if ($t) { Write-TaskLine -Path $LogPath -Text ('  ' + $t) }
            }
        } catch {
            Write-TaskLine -Path $LogPath -Text ('  could not start: ' + $_.Exception.Message)
            $rec.code = -1
        }
        try { $rec.seconds = [int](((Get-Date) - $started).TotalSeconds) } catch { $rec.seconds = 0 }
        $rec.meaning = (Get-ExitMeaning -Step $Id -Code ([int]$rec.code))
        $rec.ok = ($rec.code -eq 0 -or $rec.code -eq 1 -or $rec.code -eq 3010)
        Write-TaskLine -Path $LogPath -Text ('  exit code ' + [string]$rec.code + ' after ' + [string]$rec.seconds + 's')
        return $rec
    }

    $sys32 = ''
    try { $sys32 = Join-Path ([string]$env:SystemRoot) 'System32' } catch { $sys32 = '' }

    if ($scanDisk) {
        $null = $steps.Add((& $runStep 'chkdsk' 'chkdsk.exe' @('C:', '/scan') 3600))
    }

    $dism = Join-Path $sys32 'Dism.exe'
    if (Test-Path -LiteralPath $dism) {
        $null = $steps.Add((& $runStep 'dism' $dism @('/Online', '/Cleanup-Image', '/RestoreHealth') 3600))
    } else {
        $null = $steps.Add(@{ id = 'dism'; command = 'Dism.exe'; code = -1; ok = $false; seconds = 0; meaning = (T 'mnt.stepSkipped') })
    }

    $sfc = Join-Path $sys32 'sfc.exe'
    if (Test-Path -LiteralPath $sfc) {
        $null = $steps.Add((& $runStep 'sfc' $sfc @('/scannow') 3600))
    } else {
        $null = $steps.Add(@{ id = 'sfc'; command = 'sfc.exe'; code = -1; ok = $false; seconds = 0; meaning = (T 'mnt.stepSkipped') })
    }

    $anyBad = $false
    foreach ($st in $steps) { if (-not [bool]$st.ok) { $anyBad = $true } }
    return @{ ok = (-not $anyBad); steps = $steps }
}


# =====================================================================
# Windows Update repair: the sequence Reset-Windows-Update-Tool uses,
# minus the part that edits the registry. Folders are moved aside, never
# deleted, and can be put back.
# =====================================================================
function Get-WuRepairServices {
    return @('wuauserv', 'bits', 'cryptsvc', 'msiserver', 'dosvc', 'usosvc')
}

function Get-WuRepairFolders {
    $root = [string]$env:SystemRoot
    if (-not $root) { try { $root = Join-Path ([string]$env:SystemDrive) 'Windows' } catch { $root = '' } }
    $list = New-Object System.Collections.ArrayList
    if (-not $root) { return ,$list }
    foreach ($name in @('SoftwareDistribution', 'System32\catroot2')) {
        $p = ''
        try { $p = Join-Path $root $name } catch { $p = '' }
        if ($p) { $null = $list.Add($p) }
    }
    return ,$list
}

function Get-SwapTargetName {
    param([string]$Path, [datetime]$When)
    $stamp = $When.ToString('yyyyMMdd-HHmmss')
    return ($Path + '.old-' + $stamp)
}

function Invoke-FolderSwap {
    param([string]$Path, [string]$Target)

    $rec = @{ path = $Path; target = $Target; ok = $false; error = '' }
    if (-not $Path -or -not $Target) { $rec.error = 'no path'; return $rec }
    if (-not (Test-Path -LiteralPath $Path)) { $rec.error = 'missing'; return $rec }
    try {
        Move-Item -LiteralPath $Path -Destination $Target -Force -ErrorAction Stop
        $rec.ok = $true
    } catch {
        $rec.error = [string]$_.Exception.Message
    }
    return $rec
}

function Restore-FolderSwap {
    param([string]$Path)

    $rec = @{ path = $Path; restored = $false; from = ''; error = '' }
    if (-not $Path) { $rec.error = 'no path'; return $rec }
    $parent = ''
    try { $parent = Split-Path -Parent $Path } catch { $parent = '' }
    $leaf = ''
    try { $leaf = Split-Path -Leaf $Path } catch { $leaf = '' }
    if (-not $parent -or -not $leaf) { $rec.error = 'bad path'; return $rec }
    $cands = @()
    try { $cands = @(Get-ChildItem -LiteralPath $parent -Directory -Filter ($leaf + '.old-*') -ErrorAction SilentlyContinue | Sort-Object -Property Name -Descending) } catch { $cands = @() }
    if ($cands.Count -eq 0) { return $rec }
    $from = $cands[0].FullName
    # never overwrite something that is there now: move it aside first
    if (Test-Path -LiteralPath $Path) {
        $aside = Get-SwapTargetName -Path $Path -When (Get-Date)
        $m = Invoke-FolderSwap -Path $Path -Target $aside
        if (-not $m.ok) { $rec.error = [string]$m.error; return $rec }
    }
    try {
        Move-Item -LiteralPath $from -Destination $Path -Force -ErrorAction Stop
        $rec.restored = $true
        $rec.from = $from
    } catch {
        $rec.error = [string]$_.Exception.Message
    }
    return $rec
}

function Invoke-WorkerWuRepair {
    param([string]$PickPath)

    Initialize-Language
    $action = 'repair'
    try {
        if ($PickPath -and (Test-Path -LiteralPath $PickPath)) {
            $raw = [System.IO.File]::ReadAllText($PickPath)
            if ($raw) { $obj = $raw | ConvertFrom-Json; if ($obj.action) { $action = [string]$obj.action } }
        }
    } catch { $action = 'repair' }

    $rec = @{ ok = $true; action = $action; services = (New-Object System.Collections.ArrayList); folders = (New-Object System.Collections.ArrayList); errors = (New-Object System.Collections.ArrayList) }

    if ($action -eq 'undo') {
        foreach ($p in (Get-WuRepairFolders)) {
            $r = Restore-FolderSwap -Path $p
            $null = $rec.folders.Add($r)
            if (-not $r.restored -and $r.error) { $null = $rec.errors.Add([string]$r.error); $rec.ok = $false }
        }
        return $rec
    }

    # what is running now, so it can be started again
    $wasRunning = @{}
    foreach ($n in (Get-WuRepairServices)) {
        $st = 'unknown'
        try { $st = [string](Get-Service -Name $n -ErrorAction Stop).Status } catch { $st = 'not installed' }
        $wasRunning[$n] = ($st -eq 'Running')
        $null = $rec.services.Add(@{ name = $n; state = $st; phase = 'before' })
    }

    foreach ($n in (Get-WuRepairServices)) {
        try {
            $svc = Get-Service -Name $n -ErrorAction Stop
            if ($svc.Status -eq 'Running') {
                try { Stop-Service -Name $n -Force -ErrorAction Stop } catch {
                    $null = $rec.errors.Add([string]$n + ': ' + [string]$_.Exception.Message)
                }
            }
        } catch { }
    }

    foreach ($p in (Get-WuRepairFolders)) {
        $target = Get-SwapTargetName -Path $p -When (Get-Date)
        $r = Invoke-FolderSwap -Path $p -Target $target
        $null = $rec.folders.Add($r)
        if (-not $r.ok -and $r.error -ne 'missing') {
            $null = $rec.errors.Add([string]$r.error)
            $rec.ok = $false
        }
    }

    foreach ($n in (Get-WuRepairServices)) {
        if ([bool]$wasRunning[$n]) {
            try { Start-Service -Name $n -ErrorAction Stop } catch { $null = $rec.errors.Add([string]$n + ': ' + [string]$_.Exception.Message) }
        }
    }

    foreach ($n in (Get-WuRepairServices)) {
        $st = 'unknown'
        try { $st = [string](Get-Service -Name $n -ErrorAction Stop).Status } catch { $st = 'not installed' }
        $null = $rec.services.Add(@{ name = $n; state = $st; phase = 'after' })
    }
    return $rec
}

function Invoke-WorkerHealth {
    Initialize-Language
    $h = Get-HealthReport
    return @{ ok = $true; health = $h }
}

function Invoke-WorkerUpdateCheck {
    param([switch]$CheckOnly)
    $payload = @{
        ok = $false; error = ''; latest = ''; zipName = ''; zipUrl = ''
        sumsUrl = ''; pageUrl = ''; checkedAt = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss')
    }

    try {
        $headers = @{ 'User-Agent' = 'PCCare/' + $ScriptVersion }
        $rel = Invoke-RestMethod -Uri 'https://api.github.com/repos/omar3337x/pc-care/releases/latest' -Headers $headers -TimeoutSec 20 -ErrorAction Stop
        $payload['latest'] = [string]$rel.tag_name
        $payload['pageUrl'] = [string]$rel.html_url
        foreach ($a in @($rel.assets)) {
            $nm = [string]$a.name
            if ($nm -like '*.zip') {
                $payload['zipName'] = $nm
                $payload['zipUrl'] = [string]$a.browser_download_url
            }
            if ($nm -eq 'checksums.txt') { $payload['sumsUrl'] = [string]$a.browser_download_url }
        }
        if (-not $payload['latest']) {
            $payload['error'] = 'The release has no tag name.'
        } else {
            $payload['ok'] = $true
        }
        # A newer release is downloaded and checked here, in this background
        # process, so the window never waits on the network. Nothing is applied
        # from here: the window only receives a path and a verdict.
        $payload['newer'] = $false
        $payload['verified'] = $false
        $payload['verifyError'] = ''
        $payload['stagedZip'] = ''
        if ($payload['ok']) {
            $newer = $false
            try { $newer = ((Compare-DriverVersion ([string]$ScriptVersion) (([string]$payload['latest']) -replace '^[vV]', '')) -lt 0) } catch { $newer = $false }
            $payload['newer'] = $newer
            if ($newer) {
                if ($CheckOnly) {
                    # A check that runs by itself only looks: it asks GitHub what
                    # the newest version is and stops there. Nothing is downloaded
                    # and nothing is installed unless he presses something.
                    $payload['checkOnly'] = $true
                } elseif (-not $payload['zipUrl'] -or -not $payload['sumsUrl']) {
                    $payload['verifyError'] = 'the release does not publish both the zip and checksums.txt'
                } else {
                    $v = Invoke-UpdateStaging -ZipUrl ([string]$payload['zipUrl']) -SumsUrl ([string]$payload['sumsUrl']) -ZipName ([string]$payload['zipName'])
                    $payload['verified'] = [bool]$v.ok
                    $payload['verifyError'] = [string]$v.error
                    $payload['stagedZip'] = [string]$v.zipPath
                    Log-Line ('update: staged ' + [string]$v.zipPath + ', verified=' + [string]$v.ok + ' ' + [string]$v.error)
                }
            }
        }
        Log-Line ('update check: latest release is ' + [string]$payload['latest'])
    } catch {
        # A rate limit is not an error and not "up to date": it means GitHub
        # would not answer this time. The hourly limit is per IP and shared
        # mobile addresses use it up, so this is expected, not exceptional.
        $payload['ok'] = $false
        $msg = ''
        try { $msg = (Get-OneLine $_.Exception.Message) } catch { $msg = 'error' }
        $code = 0
        try { $code = [int]$_.Exception.Response.StatusCode } catch { $code = 0 }
        $rate = $false
        if ($code -eq 403 -or $code -eq 429) { $rate = $true }
        if ($msg -match '(?i)rate limit|too many requests|forbidden') { $rate = $true }
        $payload['rateLimited'] = $rate
        $payload['error'] = $msg
        if ($rate) {
            Log-Line 'update check: GitHub would not answer (rate limit), so nothing was checked; it is tried again on a later run'
        } else {
            Log-Line ('update check failed: ' + $msg)
        }
    }

    $payload['log'] = @($script:LogLines)
    $payload['warn'] = @($script:Warnings)
    return $payload
}

function Get-VendorGuidance {
    param($Sys, $Devices)

    $rows = New-Object System.Collections.ArrayList
    $seen = @{}

    $add = {
        param($Hardware, $Current, $Source, $Label, $Url)
        if (-not $Url) { return }
        $key = ([string]$Hardware) + '|' + ([string]$Url)
        if ($seen.ContainsKey($key)) { return }
        $seen[$key] = $true
        $null = $rows.Add([pscustomobject]@{
            Hardware = [string]$Hardware
            Current  = [string]$Current
            Source   = [string]$Source
            Label    = [string]$Label
            Url      = [string]$Url
        })
    }

    # One row for every device that has a vendor page of its own.
    foreach ($d in $Devices) {
        $v = @{ Name = [string]$d.Vendor; Url = [string]$d.VendorUrl }
        if (-not $v['Name']) {
            $v = Get-HardwareVendor -Name ([string]$d.Name) -Ids ([string]$d.HardwareId) -Maker ([string]$d.Maker)
        }
        if (-not $v['Url']) { continue }
        $null = $add.Invoke(
            (([string]$d.Class) + ': ' + [string]$d.Name),
            (([string]$d.Version + '  ' + [string]$d.Date).Trim()),
            (T-Fmt 'ven.vendorOf' @([string]$v['Name'])),
            (T-Fmt 'ven.vendorPage' @([string]$v['Name'])),
            [string]$v['Url'])
    }

    # The maker of this exact model covers everything the vendor does not publish.
    $oem = Get-OemSupport $Sys.Maker
    if ($oem) {
        $modelText = (([string]$Sys.Maker + ' ' + [string]$Sys.ModelExact).Trim())
        if ($Sys.Serial) { $modelText = (T-Fmt 'ven.serialTag' @($modelText, [string]$Sys.Serial)) }
        $null = $add.Invoke((T-Fmt 'ven.bios' @([string]$Sys.BIOS)), $Sys.BiosDate, (T-Fmt 'ven.vendorOf' @([string]$oem.Name)), (T-Fmt 'ven.biosSupport' @([string]$oem.Name)), $oem.Url)
        $null = $add.Invoke((T-Fmt 'ven.whole' @($modelText)), '', (T-Fmt 'ven.vendorOf' @([string]$oem.Name)), (T-Fmt 'ven.wholeSupport' @([string]$oem.Name)), $oem.Url)
    }

    $catalog = 'https://www.catalog.update.microsoft.com/Search.aspx?q='
    $null = $add.Invoke((T 'ven.anyDevice'), '', 'Microsoft', (T 'ven.catalog'), ($catalog + [uri]::EscapeDataString('driver')))

    return ,$rows
}

function Get-DriverPolicyFacts {
    $facts = New-Object System.Collections.ArrayList

    $v = $null
    try {
        $v = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' -Name 'ExcludeWUDriversInQualityUpdate' -ErrorAction Stop).ExcludeWUDriversInQualityUpdate
    } catch { $v = $null }
    if ($null -eq $v) {
        $null = $facts.Add([pscustomobject]@{ Name = 'ExcludeWUDriversInQualityUpdate'; Value = (T 'pol.notSet'); Meaning = (T 'pol.excl.notset') })
    } elseif ([int]$v -eq 1) {
        $null = $facts.Add([pscustomobject]@{ Name = 'ExcludeWUDriversInQualityUpdate'; Value = '1'; Meaning = (T 'pol.excl.block') })
    } else {
        $null = $facts.Add([pscustomobject]@{ Name = 'ExcludeWUDriversInQualityUpdate'; Value = [string]$v; Meaning = (T 'pol.excl.ok') })
    }

    $s = $null
    try {
        $s = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DriverSearching' -Name 'SearchOrderConfig' -ErrorAction Stop).SearchOrderConfig
    } catch { $s = $null }
    if ($null -eq $s) {
        $null = $facts.Add([pscustomobject]@{ Name = 'DriverSearching\SearchOrderConfig'; Value = (T 'pol.notSet'); Meaning = (T 'pol.order.notset') })
    } else {
        $sv = -1
        try { $sv = [int]$s } catch { $sv = -1 }
        $meaning = (T-Fmt 'pol.order.other' @([string]$s))
        if ($sv -eq 0) { $meaning = (T 'pol.order.0') }
        if ($sv -eq 1) { $meaning = (T 'pol.order.1') }
        if ($sv -eq 2) { $meaning = (T 'pol.order.2') }
        if ($sv -eq 4) { $meaning = (T 'pol.order.4') }
        $null = $facts.Add([pscustomobject]@{ Name = 'DriverSearching\SearchOrderConfig'; Value = [string]$s; Meaning = $meaning })
    }

    try {
        $svc = Get-Service -Name 'wuauserv' -ErrorAction Stop
        $null = $facts.Add([pscustomobject]@{ Name = 'Service wuauserv (Windows Update)'; Value = [string]$svc.Status; Meaning = (T 'pol.svc') })
        try {
            $wuM = Get-WuHealth
            $wuVal = (Get-WuAgeText -AgeDays ([int]$wuM.ageDays))
            if ([string]$wuM.level -ne 'none') { $wuVal = $wuVal + '  ·  ' + (T-Fmt 'rep.wuFails' @([string]$wuM.failures)) }
            $null = $facts.Add([pscustomobject]@{ Name = (T 'wu.factName'); Value = $wuVal; Meaning = (T 'wu.factMeaning') })
        } catch { }
    } catch {
        $null = $facts.Add([pscustomobject]@{ Name = 'Service wuauserv (Windows Update)'; Value = (T 'rep.unknown'); Meaning = (T 'pol.svcUnknown') })
    }

    return ,$facts
}


# =====================================================================
# Health check: disks, battery, memory and the System log.
# Everything here only reads. Nothing is changed, deleted or installed.
# Windows is the only source: no vendor tool, no bundled binary.
# =====================================================================
function Get-ErrorNote {
    param([int]$Id)
    if ($Id -eq 41) { return (T 'diag.errNote41') }
    if ($Id -eq 6008) { return (T 'diag.errNote6008') }
    if ($Id -eq 7) { return (T 'diag.errNote7') }
    if ($Id -eq 11) { return (T 'diag.errNote11') }
    if ($Id -eq 51) { return (T 'diag.errNote51') }
    if ($Id -eq 153) { return (T 'diag.errNote153') }
    if ($Id -eq 17) { return (T 'diag.errNote17') }
    if ($Id -eq 18) { return (T 'diag.errNote18') }
    if ($Id -eq 19) { return (T 'diag.errNote19') }
    if ($Id -eq 1001) { return (T 'diag.errNote1001') }
    return ''
}

function Get-ErrorPlain {
    # What a record means, in words a person can act on. The provider and the
    # id stay out of it: they belong in the log, not on the card.
    param([string]$Source, [int]$Id)
    if ($Id -eq 10010) { return (T 'errp.dcom10') }
    if ($Id -eq 10016) { return (T 'errp.dcomPerm') }
    if ($Id -eq 10005) { return (T 'errp.dcomStart') }
    if ($Id -eq 7000 -or $Id -eq 7009 -or $Id -eq 7011 -or $Id -eq 7031 -or $Id -eq 7034 -or $Id -eq 7023) { return (T 'errp.svc') }
    if ($Id -eq 22 -or $Id -eq 6008 -or $Id -eq 6005 -or $Id -eq 6006) { return (T 'errp.log') }
    $note = Get-ErrorNote $Id
    if ($note) { return $note }
    return (T 'errp.generic')
}

function Get-HealthWord {
    param([string]$Word)
    if (-not $Word) { return (T 'rep.unknown') }
    if ($Word -eq 'Healthy') { return (T 'diag.healthy') }
    if ($Word -eq 'Warning') { return (T 'diag.warning') }
    if ($Word -eq 'Unhealthy') { return (T 'diag.unhealthy') }
    return $Word
}

# =====================================================================
# The drive's own numbers, read directly.
#
# Two reads sit in front of the wording "the drive does not report this":
#   1. the Windows storage counters (Get-StorageReliabilityCounter). This is
#      the storage subsystem, not WMI: WMI and CIM carry no SMART data at
#      all, which is a different path and is not used here.
#   2. the drive's own health structures, read through DeviceIoControl in
#      the C# below: the NVMe health information log page 0x02, or the ATA
#      SMART data. No vendor tool, no download, nothing outside Windows.
# Every value carries the read that produced it, and a value neither read
# produced stays unknown.
# =====================================================================
$script:SmartSource = @'
using System;
using System.Runtime.InteropServices;
using System.Text;

// Reading a drive's own health numbers through DeviceIoControl.
// Nothing here is a vendor tool and nothing is downloaded: it is the
// documented Windows storage interface plus the two published drive
// structures (NVMe health information log page 0x02, ATA SMART data).
//
// Every method returns plain text lines "key=value". The PowerShell side
// parses those lines, so a value that this code did not read is simply
// absent and never invented here.
public static class DriverToolSmart
{
    const uint GENERIC_READ = 0x80000000;
    const uint FILE_SHARE_READ = 0x00000001;
    const uint FILE_SHARE_WRITE = 0x00000002;
    const uint OPEN_EXISTING = 3;
    const uint METHOD_BUFFERED = 0;
    const uint FILE_READ_ACCESS = 1;
    const uint FILE_WRITE_ACCESS = 2;

    static uint Ctl(uint device, uint function, uint method, uint access)
    {
        return (device << 16) | (access << 14) | (function << 2) | method;
    }

    // IOCTL_DISK_BASE is 0x07, IOCTL_STORAGE_BASE is 0x2D (winioctl.h).
    static readonly uint IOCTL_STORAGE_QUERY_PROPERTY     = Ctl(0x2D, 0x0500, METHOD_BUFFERED, 0);
    static readonly uint IOCTL_SMART_RECEIVE_DRIVE_DATA   = Ctl(0x07, 0x0012, METHOD_BUFFERED, FILE_READ_ACCESS | FILE_WRITE_ACCESS);
    static readonly uint IOCTL_ATA_PASS_THROUGH           = Ctl(0x07, 0x0041, METHOD_BUFFERED, FILE_READ_ACCESS | FILE_WRITE_ACCESS);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern IntPtr CreateFileW(string name, uint access, uint share, IntPtr security,
                                     uint disposition, uint flags, IntPtr template);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(IntPtr handle, uint code, byte[] inBuffer, int inSize,
                                       byte[] outBuffer, int outSize, out int returned, IntPtr overlapped);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool CloseHandle(IntPtr handle);

    // STORAGE_PROPERTY_QUERY, followed by STORAGE_PROTOCOL_SPECIFIC_DATA in
    // the same input buffer. Both are fixed size, so the offsets are stable.
    const int PROPERTY_QUERY_SIZE = 8;
    const int PROTOCOL_DATA_SIZE = 40;
    const int DESCRIPTOR_HEADER = 8;      // ULONG Version; ULONG Size;

    const uint STORAGE_PROPERTY_ID_17 = 17;   // StorageDeviceProtocolSpecificProperty
    const uint STORAGE_PROPERTY_ID_49 = 49;   // same property in older headers
    const uint STORAGE_PROPERTY_ID_16 = 16;   // StorageAdapterProtocolSpecificProperty: the same log page through the controller
    const uint PROPERTY_STANDARD_QUERY = 0;
    const uint PROTOCOL_TYPE_NVME = 3;
    const uint NVME_DATA_TYPE_LOG_PAGE = 2;
    const uint NVME_HEALTH_LOG_PAGE = 0x02;
    const int NVME_LOG_SIZE = 512;

    // ------------------------------------------------------------------
    // public entry point: read the drive behind \\.\PhysicalDriveN
    // ------------------------------------------------------------------
    public static string Read(int diskNumber)
    {
        StringBuilder log = new StringBuilder();
        IntPtr h = IntPtr.Zero;
        string device = @"\\.\PhysicalDrive" + diskNumber.ToString();
        try
        {
            h = CreateFileW(device, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE,
                            IntPtr.Zero, OPEN_EXISTING, 0, IntPtr.Zero);
            if (h == IntPtr.Zero || h == new IntPtr(-1))
            {
                int err = Marshal.GetLastWin32Error();
                return "path=none\nstage=open\nerror=" + err + "\n";
            }

            string nvme = TryNvme(h, log);
            if (nvme != null) { return "path=NVMe\n" + nvme + "log=" + OneLine(log.ToString()) + "\n"; }

            string ata = TryAta(h, log);
            if (ata != null) { return "path=ATA\n" + ata + "log=" + OneLine(log.ToString()) + "\n"; }

            return "path=none\nstage=both\nerror=" + OneLine(log.ToString()) + "\n";
        }
        catch (Exception ex)
        {
            return "path=none\nstage=exception\nerror=" + OneLine(ex.GetType().Name + ": " + ex.Message) + "\n";
        }
        finally
        {
            if (h != IntPtr.Zero && h != new IntPtr(-1)) { try { CloseHandle(h); } catch { } }
        }
    }

    static string OneLine(string s)
    {
        if (s == null) return "";
        return s.Replace("\r", " ").Replace("\n", " ").Replace("|", "/").Trim();
    }

    // ------------------------------------------------------------------
    // NVMe: IOCTL_STORAGE_QUERY_PROPERTY + StorageDeviceProtocolSpecificProperty
    // ------------------------------------------------------------------
    static string TryNvme(IntPtr h, StringBuilder log)
    {
        uint[] ids = new uint[] { STORAGE_PROPERTY_ID_17, STORAGE_PROPERTY_ID_49, STORAGE_PROPERTY_ID_16 };
        foreach (uint id in ids)
        {
            byte[] inBuf = new byte[PROPERTY_QUERY_SIZE + PROTOCOL_DATA_SIZE];
            WriteU32(inBuf, 0, id);
            WriteU32(inBuf, 4, PROPERTY_STANDARD_QUERY);
            int pd = PROPERTY_QUERY_SIZE;
            WriteU32(inBuf, pd + 0, PROTOCOL_TYPE_NVME);
            WriteU32(inBuf, pd + 4, NVME_DATA_TYPE_LOG_PAGE);
            WriteU32(inBuf, pd + 8, NVME_HEALTH_LOG_PAGE);
            WriteU32(inBuf, pd + 12, 0);
            WriteU32(inBuf, pd + 16, PROTOCOL_DATA_SIZE);
            WriteU32(inBuf, pd + 20, NVME_LOG_SIZE);
            WriteU32(inBuf, pd + 24, 0);

            int outSize = DESCRIPTOR_HEADER + PROTOCOL_DATA_SIZE + NVME_LOG_SIZE;
            byte[] outBuf = new byte[outSize];
            int returned = 0;
            bool ok = DeviceIoControl(h, IOCTL_STORAGE_QUERY_PROPERTY, inBuf, inBuf.Length,
                                      outBuf, outBuf.Length, out returned, IntPtr.Zero);
            if (!ok)
            {
                log.Append("query" + id.ToString() + "=err" + Marshal.GetLastWin32Error() + ";");
                continue;
            }
            int dataOffset = DESCRIPTOR_HEADER + (int)ReadU32(outBuf, DESCRIPTOR_HEADER + 16);
            int dataLength = (int)ReadU32(outBuf, DESCRIPTOR_HEADER + 20);
            if (dataOffset < DESCRIPTOR_HEADER + PROTOCOL_DATA_SIZE || dataOffset >= outBuf.Length)
            {
                dataOffset = DESCRIPTOR_HEADER + PROTOCOL_DATA_SIZE;
            }
            if (dataLength <= 0 || dataLength > NVME_LOG_SIZE) { dataLength = NVME_LOG_SIZE; }
            if (dataOffset + dataLength > outBuf.Length) { dataLength = outBuf.Length - dataOffset; }
            if (dataLength < 192)
            {
                log.Append("query" + id.ToString() + "=short" + dataLength.ToString() + ";");
                continue;
            }
            byte[] page = new byte[dataLength];
            Array.Copy(outBuf, dataOffset, page, 0, dataLength);
            string body = ParseNvme(page);
            if (body.Length == 0) { log.Append("query" + id.ToString() + "=empty;"); continue; }
            log.Append("query" + id.ToString() + "=ok;len" + dataLength.ToString() + ";");
            // the bytes themselves, so the offsets can be checked against what
            // the drive actually sent rather than against an assumption
            log.Append("hex=" + OneLine(HexDump(page, 200)) + ";");
            return "property=" + id.ToString() + "\n" + body;
        }
        return null;
    }

    // The NVMe health information log page, per the NVMe base spec. The
    // offsets below are the spec's own byte offsets in the 512 byte page:
    //   0 critical warning, 1-2 composite temperature in kelvin, 3 available
    //   spare, 4 spare threshold, 5 percentage used, 32 data units read,
    //   48 data units written, 112 power cycles, 128 power on hours,
    //   144 unsafe shutdowns, 160 media and data integrity errors,
    //   176 error information log entries.
    // The 128 bit counters are little endian; the low 64 bits are plenty.
    public static string ParseNvme(byte[] d)
    {
        if (d == null || d.Length < 192) { return ""; }
        StringBuilder sb = new StringBuilder();

        // every field is read only when the whole field arrived
        int tempK = (int)d[1] | ((int)d[2] << 8);
        if (tempK > 200 && tempK < 400) { sb.Append("temp=" + (tempK - 273).ToString() + "\n"); }
        sb.Append("spare=" + ((int)d[3]).ToString() + "\n");
        sb.Append("used=" + ((int)d[5]).ToString() + "\n");

        ulong unitsRead = ReadU64(d, 32);
        ulong unitsWritten = ReadU64(d, 48);
        ulong powerCycles = ReadU64(d, 112);
        ulong poh = ReadU64(d, 128);
        ulong unsafeShutdowns = ReadU64(d, 144);
        ulong mediaErrors = ReadU64(d, 160);
        ulong errorEntries = ReadU64(d, 176);

        // An all-zero health block is not a drive that has never run: it is a
        // block that came back empty. Reporting zeros there would be a number
        // someone believes, so nothing is reported at all.
        if (poh == 0UL && unsafeShutdowns == 0UL && mediaErrors == 0UL && powerCycles == 0UL && errorEntries == 0UL)
        {
            sb.Append("emptyblock=1\n");
            return sb.ToString();
        }

        sb.Append("poh=" + poh.ToString() + "\n");
        sb.Append("unsafe=" + unsafeShutdowns.ToString() + "\n");
        sb.Append("media=" + mediaErrors.ToString() + "\n");
        sb.Append("powercycles=" + powerCycles.ToString() + "\n");
        sb.Append("errentries=" + errorEntries.ToString() + "\n");
        sb.Append("unitsRead=" + unitsRead.ToString() + "\n");
        sb.Append("unitsWritten=" + unitsWritten.ToString() + "\n");
        sb.Append("warning=" + ((int)d[0]).ToString() + "\n");
        return sb.ToString();
    }

    // The first 200 bytes of whatever came back, so the offsets can be checked
    // against real bytes instead of against an assumption.
    public static string HexDump(byte[] d, int length)
    {
        if (d == null) { return ""; }
        if (length > d.Length) { length = d.Length; }
        if (length > 200) { length = 200; }
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < length; i++)
        {
            if (i % 16 == 0) { if (i > 0) { sb.Append("\n"); } sb.Append(i.ToString("D3") + ": "); }
            sb.Append(d[i].ToString("X2") + " ");
        }
        return sb.ToString();
    }

    // ------------------------------------------------------------------
    // ATA: SMART READ DATA through the documented disk ioctl, then a
    // pass-through attempt for drives whose bridge refuses the first.
    // ------------------------------------------------------------------
    static string TryAta(IntPtr h, StringBuilder log)
    {
        byte[] block = SmartReceive(h, log);
        if (block == null) { block = AtaPassThrough(h, log); }
        if (block == null) { return null; }
        string body = ParseAta(block);
        if (body.Length == 0) { return null; }
        return body;
    }

    static byte[] SmartReceive(IntPtr h, StringBuilder log)
    {
        // SENDCMDINPARAMS: cBufferSize, IDEREGS (8), bDriveNumber, bReserved[3],
        // dwReserved[4], then the data buffer. The fixed part is 32 bytes.
        const int IN_HEADER = 32;
        byte[] inBuf = new byte[IN_HEADER + 512];
        WriteU32(inBuf, 0, 512);          // cBufferSize
        inBuf[4] = 0xD0;                  // bFeaturesReg: SMART READ DATA
        inBuf[5] = 0x01;                  // bSectorCountReg
        inBuf[6] = 0x01;                  // bSectorNumberReg
        inBuf[7] = 0x4F;                  // bCylLowReg
        inBuf[8] = 0xC2;                  // bCylHighReg
        inBuf[9] = 0xA0;                  // bDriveHeadReg
        inBuf[10] = 0xB0;                 // bCommandReg: SMART
        inBuf[11] = 0x00;
        inBuf[12] = 0x00;                 // bDriveNumber

        // SENDCMDOUTPARAMS: cBufferSize (4) + DRIVERSTATUS (12) + data
        const int OUT_HEADER = 16;
        byte[] outBuf = new byte[OUT_HEADER + 512];
        int returned = 0;
        bool ok = DeviceIoControl(h, IOCTL_SMART_RECEIVE_DRIVE_DATA, inBuf, inBuf.Length,
                                  outBuf, outBuf.Length, out returned, IntPtr.Zero);
        if (!ok)
        {
            log.Append("smartReceive=err" + Marshal.GetLastWin32Error() + ";");
            return null;
        }
        if (returned < OUT_HEADER + 512) { log.Append("smartReceive=short" + returned.ToString() + ";"); return null; }
        if (outBuf[4] != 0) { log.Append("smartReceive=driver" + ((int)outBuf[4]).ToString() + ";"); return null; }
        byte[] block = new byte[512];
        Array.Copy(outBuf, OUT_HEADER, block, 0, 512);
        log.Append("smartReceive=ok;");
        return block;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct ATA_PASS_THROUGH_EX
    {
        public ushort Length;
        public ushort AtaFlags;
        public byte PathId;
        public byte TargetId;
        public byte Lun;
        public byte ReservedAsUchar;
        public uint DataTransferLength;
        public uint TimeOutValue;
        public uint ReservedAsUlong;
        public IntPtr DataBufferOffset;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 8)]
        public byte[] PreviousTaskFile;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 8)]
        public byte[] CurrentTaskFile;
    }

    static byte[] AtaPassThrough(IntPtr h, StringBuilder log)
    {
        int structSize = Marshal.SizeOf(typeof(ATA_PASS_THROUGH_EX));
        byte[] buf = new byte[structSize + 512];
        ATA_PASS_THROUGH_EX apt = new ATA_PASS_THROUGH_EX();
        apt.Length = (ushort)structSize;
        apt.AtaFlags = 0x02;                 // ATA_FLAGS_DATA_IN
        apt.DataTransferLength = 512;
        apt.TimeOutValue = 10;
        apt.DataBufferOffset = new IntPtr(structSize);
        apt.PreviousTaskFile = new byte[8];
        apt.CurrentTaskFile = new byte[8];
        apt.CurrentTaskFile[0] = 0x01;       // Features
        apt.CurrentTaskFile[1] = 0x01;       // Sector count
        apt.CurrentTaskFile[2] = 0x01;       // Sector number
        apt.CurrentTaskFile[3] = 0x4F;       // Cylinder low
        apt.CurrentTaskFile[4] = 0xC2;       // Cylinder high
        apt.CurrentTaskFile[5] = 0xA0;       // Drive/head
        apt.CurrentTaskFile[6] = 0xB0;       // Command: SMART
        IntPtr p = Marshal.AllocHGlobal(structSize);
        try
        {
            Marshal.StructureToPtr(apt, p, false);
            Marshal.Copy(p, buf, 0, structSize);
        }
        finally { Marshal.FreeHGlobal(p); }

        int returned = 0;
        bool ok = DeviceIoControl(h, IOCTL_ATA_PASS_THROUGH, buf, buf.Length,
                                  buf, buf.Length, out returned, IntPtr.Zero);
        if (!ok)
        {
            log.Append("ataPassThrough=err" + Marshal.GetLastWin32Error() + ";");
            return null;
        }
        if (returned < structSize + 512) { log.Append("ataPassThrough=short" + returned.ToString() + ";"); return null; }
        byte[] block = new byte[512];
        Array.Copy(buf, structSize, block, 0, 512);
        log.Append("ataPassThrough=ok;");
        return block;
    }

    // 512 byte ATA SMART READ DATA block: revision (2 bytes), then 30 entries of
    // 12 bytes: id, flags (2), value, worst, raw (6 bytes, little endian).
    public static string ParseAta(byte[] d)
    {
        if (d == null || d.Length < 362) { return ""; }
        int poh = -1;
        int a5 = -1, a187 = -1, a188 = -1, a197 = -1, a198 = -1;
        for (int i = 0; i < 30; i++)
        {
            int p = 2 + (i * 12);
            int id = d[p];
            if (id == 0) { continue; }
            long raw = ReadU48(d, p + 5);
            if (id == 9) { poh = (int)(raw > int.MaxValue ? int.MaxValue : raw); }
            else if (id == 5) { a5 = (int)(raw > int.MaxValue ? int.MaxValue : raw); }
            else if (id == 187) { a187 = (int)(raw > int.MaxValue ? int.MaxValue : raw); }
            else if (id == 188) { a188 = (int)(raw > int.MaxValue ? int.MaxValue : raw); }
            else if (id == 197) { a197 = (int)(raw > int.MaxValue ? int.MaxValue : raw); }
            else if (id == 198) { a198 = (int)(raw > int.MaxValue ? int.MaxValue : raw); }
        }
        StringBuilder sb = new StringBuilder();
        if (poh >= 0) { sb.Append("poh=" + poh.ToString() + "\n"); }
        if (a5 >= 0) { sb.Append("reallocated=" + a5.ToString() + "\n"); }
        if (a187 >= 0) { sb.Append("reportedUncorrectable=" + a187.ToString() + "\n"); }
        if (a188 >= 0) { sb.Append("commandTimeout=" + a188.ToString() + "\n"); }
        if (a197 >= 0) { sb.Append("pendingSectors=" + a197.ToString() + "\n"); }
        if (a198 >= 0) { sb.Append("offlineUncorrectable=" + a198.ToString() + "\n"); }
        return sb.ToString();
    }

    // ------------------------------------------------------------------
    static void WriteU32(byte[] b, int o, uint v)
    {
        b[o] = (byte)(v & 0xFF); b[o + 1] = (byte)((v >> 8) & 0xFF);
        b[o + 2] = (byte)((v >> 16) & 0xFF); b[o + 3] = (byte)((v >> 24) & 0xFF);
    }

    static uint ReadU32(byte[] b, int o)
    {
        return (uint)(b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24));
    }

    static ulong ReadU64(byte[] b, int o)
    {
        if (o + 8 > b.Length) { return 0; }
        ulong v = 0;
        for (int i = 7; i >= 0; i--) { v = (v << 8) | b[o + i]; }
        return v;
    }

    static long ReadU48(byte[] b, int o)
    {
        if (o + 6 > b.Length) { return 0; }
        long v = 0;
        for (int i = 5; i >= 0; i--) { v = (v << 8) | b[o + i]; }
        return v;
    }
}

'@
$script:SmartState = ''

function Initialize-SmartType {
    # Compiles once per run. Returns '' when it is ready, or the reason it is not.
    if ($script:SmartState -eq 'ok') { return '' }
    if ($script:SmartState) { return $script:SmartState }
    try {
        $have = $false
        try { if ('DriverToolSmart' -as [type]) { $have = $true } } catch { $have = $false }
        if (-not $have) {
            Add-Type -TypeDefinition $script:SmartSource -Language CSharp -ErrorAction Stop
        }
        $script:SmartState = 'ok'
        return ''
    } catch {
        $msg = ''
        try { $msg = (Get-OneLine $_.Exception.Message) } catch { $msg = 'unknown error' }
        $script:SmartState = $msg
        Log-Line ('smart: the direct read could not be prepared: ' + $msg)
        return $msg
    }
}

function Convert-SmartLines {
    # "key=value" lines into a map. An absent key means this code did not read it.
    param([string]$Text)
    $h = @{}
    if (-not $Text) { return $h }
    foreach ($ln in ($Text -split "`n")) {
        $t = ([string]$ln).Trim()
        if (-not $t) { continue }
        $i = $t.IndexOf('=')
        if ($i -lt 1) { continue }
        $k = $t.Substring(0, $i).Trim()
        $v = $t.Substring($i + 1).Trim()
        if ($k) { $h[$k] = $v }
    }
    return $h
}

function Invoke-DriveSmartRead {
    param([int]$DiskNumber)

    $out = @{ path = 'none'; values = @{}; error = ''; log = ''; property = 0; stage = ''; prepared = $true }
    $why = Initialize-SmartType
    if ($why) { $out.error = $why; $out.prepared = $false; return $out }
    if ($DiskNumber -lt 0) { $out.error = 'the disk number is not known'; return $out }
    $raw = ''
    try {
        $raw = [string][DriverToolSmart]::Read($DiskNumber)
    } catch {
        $msg = ''
        try { $msg = (Get-OneLine $_.Exception.Message) } catch { $msg = 'unknown error' }
        $out.error = $msg
        Log-Line ('smart: reading drive ' + [string]$DiskNumber + ' failed: ' + $msg)
        return $out
    }
    $map = Convert-SmartLines $raw
    $out.values = $map
    if ($map.ContainsKey('path')) { $out.path = [string]$map['path'] }
    if ($map.ContainsKey('error')) { $out.error = [string]$map['error'] }
    if ($map.ContainsKey('stage')) { $out.stage = [string]$map['stage'] }
    if ($map.ContainsKey('log')) { $out.log = [string]$map['log'] }
    if ($map.ContainsKey('property')) { try { $out.property = [int]$map['property'] } catch { $out.property = 0 } }
    Log-Line ('smart: drive ' + [string]$DiskNumber + ' -> path ' + [string]$out.path + '; ' + [string]$out.log)
    return $out
}

function Get-DriveProbePath {
    try { return (Join-Path (Get-DataDir) 'PCCare.driveprobe.json') } catch { return '' }
}

function Save-DriveProbe {
    # Run by the copy that has no administrator rights, right before it asks
    # Windows for them. It records what the Windows counters gave at that
    # moment, so the elevated run can show both answers.
    $path = Get-DriveProbePath
    if (-not $path) { return }
    $rec = @{
        when = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        elevated = $false
        path = 'Get-StorageReliabilityCounter'
        disk = -1
        model = ''
        values = @{}
        error = ''
        note = ''
    }
    try { $rec.elevated = (Test-Admin) } catch { $rec.elevated = $false }
    try {
        $d = $null
        try { $d = @(Get-PhysicalDisk -ErrorAction Stop) | Select-Object -First 1 } catch { $d = $null }
        if ($null -ne $d) {
            try { $rec.disk = [int]$d.DeviceId } catch { $rec.disk = -1 }
            $rec.model = [string]$d.FriendlyName
            $rc = $null
            try { $rc = Get-StorageReliabilityCounter -PhysicalDisk $d -ErrorAction Stop } catch {
                $rc = $null
                try { $rec.error = (Get-OneLine $_.Exception.Message) } catch { $rec.error = 'error' }
            }
            if ($null -ne $rc) {
                foreach ($pair in @(@('powerOn', 'PowerOnHours'), @('readErrors', 'ReadErrorsTotal'), @('writeErrors', 'WriteErrorsTotal'), @('readErrorsUnc', 'ReadErrorsUncorrected'), @('writeErrorsUnc', 'WriteErrorsUncorrected'), @('wear', 'Wear'), @('temp', 'Temperature'))) {
                    $v = $null
                    try { $v = $rc.($pair[1]) } catch { $v = $null }
                    if ($null -ne $v -and [string]$v -ne '') { $rec.values[$pair[0]] = [string]$v }
                }
            }
        } else {
            $rec.note = 'no physical disk was reported'
        }
    } catch {
        try { $rec.error = (Get-OneLine $_.Exception.Message) } catch { $rec.error = 'error' }
    }
    try {
        $json = ($rec | ConvertTo-Json -Depth 4)
        [System.IO.File]::WriteAllText($path, $json, (New-Object System.Text.UTF8Encoding($false)))
        Log-Line ('administrator: recorded what the counters gave before asking for rights: ' + [string]($rec.values.Count) + ' value(s)')
    } catch { }
}

function Read-DriveProbe {
    # The recorded non-elevated attempt, when it is recent enough to be this run.
    $path = Get-DriveProbePath
    if (-not $path) { return $null }
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $rec = $null
    try {
        $raw = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
        if ($raw -and $raw.Trim()) { $rec = ($raw | ConvertFrom-Json) }
    } catch { $rec = $null }
    if ($null -eq $rec) { return $null }
    $when = $null
    try { $when = [datetime]::Parse([string]$rec.when) } catch { $when = $null }
    if ($null -eq $when) { return $null }
    try { if (((Get-Date) - $when).TotalMinutes -gt 45) { return $null } } catch { return $null }
    $h = @{ when = $when; elevated = $false; model = ''; disk = -1; values = @{}; error = ''; note = '' }
    try { $h.elevated = [bool]$rec.elevated } catch { $h.elevated = $false }
    try { $h.model = [string]$rec.model } catch { $h.model = '' }
    try { $h.disk = [int]$rec.disk } catch { $h.disk = -1 }
    try { $h.error = [string]$rec.error } catch { $h.error = '' }
    try { $h.note = [string]$rec.note } catch { $h.note = '' }
    try { foreach ($pr in $rec.values.PSObject.Properties) { $h.values[[string]$pr.Name] = [string]$pr.Value } } catch { }
    return $h
}

function Get-ProbeSummary {
    # One short line about what the non-elevated attempt returned.
    param($Probe)
    if ($null -eq $Probe) { return '' }
    $parts = New-Object System.Collections.ArrayList
    $labels = @(@('powerOn', 'cd.powerOn'), @('readErrors', 'cd.readErr'), @('writeErrors', 'cd.writeErr'))
    foreach ($pair in $labels) {
        $v = ''
        try { if ($Probe.values.ContainsKey($pair[0])) { $v = [string]$Probe.values[$pair[0]] } } catch { $v = '' }
        if ($v -ne '') { $null = $parts.Add((T $pair[1]) + ' ' + $v) }
    }
    if ($parts.Count -gt 0) { return (@($parts) -join ', ') }
    $why = [string]$Probe.error
    if ($why) { return ((T 'cd.pathBlank') + ' (' + $why + ')') }
    return (T 'cd.pathBlank')
}

function Get-HealthDisks {
    param([bool]$Elevated = $false)

    $out = New-Object System.Collections.ArrayList
    $isAdmin = $Elevated
    try { $isAdmin = (Test-Admin) } catch { $isAdmin = $Elevated }
    $probe = $null
    try { $probe = Read-DriveProbe } catch { $probe = $null }

    $disks = @()
    try { $disks = @(Get-PhysicalDisk -ErrorAction Stop) } catch { $disks = @() }

    $position = -1
    foreach ($d in $disks) {
        $position = $position + 1
        $rec = @{
            model = [string]$d.FriendlyName
            media = [string]$d.MediaType
            sizeGb = 0
            health = [string]$d.HealthStatus
            temp = ''
            wear = ''
            readErrors = ''
            writeErrors = ''
            powerOn = ''
            verdict = 'ok'
            elevated = $isAdmin
            paths = @()
            extras = @()
            attempts = @()
        }
        try { $rec.sizeGb = [math]::Round(([double]$d.Size / 1GB), 0) } catch { }
        $diskNumber = -1
        try { $diskNumber = [int]$d.DeviceId } catch { $diskNumber = -1 }

        # ---------------- read 1: the Windows storage counters
        # Not WMI and not CIM: this is the storage subsystem's own reliability
        # counters, which is a different path and does carry these values.
        $counterErr = ''
        $rc = $null
        try { $rc = Get-StorageReliabilityCounter -PhysicalDisk $d -ErrorAction Stop } catch {
            $rc = $null
            try { $counterErr = (Get-OneLine $_.Exception.Message) } catch { $counterErr = 'error' }
        }
        $counters = @{}
        foreach ($k in @('powerOn', 'readErrors', 'writeErrors', 'readErrorsUnc', 'writeErrorsUnc', 'wear', 'temp')) {
            $counters[$k] = (New-HealthValue -Status 'unavailable' -Source (T 'cd.srcCounters') -Note (T 'st.noValue'))
        }
        if ($null -ne $rc) {
            $pairs = @(
                @('powerOn', 'PowerOnHours'), @('readErrors', 'ReadErrorsTotal'), @('writeErrors', 'WriteErrorsTotal'),
                @('readErrorsUnc', 'ReadErrorsUncorrected'), @('writeErrorsUnc', 'WriteErrorsUncorrected'),
                @('wear', 'Wear'), @('temp', 'Temperature')
            )
            foreach ($pair in $pairs) {
                $v = $null
                try { $v = $rc.($pair[1]) } catch { $v = $null }
                if ($null -ne $v -and [string]$v -ne '') {
                    if ($pair[0] -eq 'wear') {
                        $counters[$pair[0]] = (New-HealthValue -Value (T-Fmt 'diag.pct' @([string]$v)) -Source (T 'cd.srcCounters'))
                    } else {
                        $counters[$pair[0]] = (New-HealthValue -Value ([string]$v) -Source (T 'cd.srcCounters'))
                    }
                }
            }
        }
        $gotCounters = 0
        foreach ($k in @('powerOn', 'readErrors', 'writeErrors', 'readErrorsUnc', 'writeErrorsUnc', 'wear', 'temp')) {
            if ([string]$counters[$k].status -eq 'available') { $gotCounters = $gotCounters + 1 }
        }
        $rec.paths = @()
        if ($gotCounters -gt 0) {
            $rec.paths += @{ name = 'cd.pathCounters'; status = 'ok'; detail = '' }
        } elseif ($counterErr) {
            $rec.paths += @{ name = 'cd.pathCounters'; status = 'error'; detail = $counterErr }
        } else {
            $rec.paths += @{ name = 'cd.pathCounters'; status = 'blank'; detail = '' }
        }
        $rec.attempts += ('Get-StorageReliabilityCounter: ' + $(if ($gotCounters -gt 0) { 'answered ' + [string]$gotCounters + '/7' } elseif ($counterErr) { 'error ' + $counterErr } else { 'no value' }))

        # ---------------- read 2: the drive's own health structures
        $needDirect = $false
        foreach ($k in @('powerOn', 'readErrors', 'writeErrors')) {
            if ([string]$counters[$k].status -ne 'available') { $needDirect = $true }
        }
        $smart = $null
        if ($needDirect) {
            $smart = Invoke-DriveSmartRead -DiskNumber $diskNumber
            $sv = $null
            try { $sv = $smart.values } catch { $sv = $null }
            $smartPath = ''
            try { $smartPath = [string]$smart.path } catch { $smartPath = 'none' }

            if ($null -ne $sv -and $smartPath -eq 'NVMe') {
                # a block that came back all zeros is an empty block, not a drive
                # that never ran: nothing is taken from it
                if ($sv.ContainsKey('emptyblock')) {
                    $rec.paths += @{ name = 'cd.pathNvme'; status = 'blank'; detail = 'the drive returned an empty health block' }
                    $rec.attempts += 'DeviceIoControl: NVMe health block came back all zeros, nothing taken from it'
                    $smartPath = 'none'
                    $rec.smartPath = 'none'
                    $sv = $null
                }
            }
            if ($null -ne $sv -and $smartPath -eq 'NVMe') {
                if ([string]$counters['powerOn'].status -ne 'available' -and $sv.ContainsKey('poh')) {
                    $counters['powerOn'] = (New-HealthValue -Value ([string]$sv['poh']) -Source (T 'cd.srcNvme') -Note (T 'cd.nvmeUnit'))
                }
                if ([string]$counters['wear'].status -ne 'available' -and $sv.ContainsKey('used')) {
                    $counters['wear'] = (New-HealthValue -Value (T-Fmt 'diag.pct' @([string]$sv['used'])) -Source (T 'cd.srcNvme') -Note (T 'cd.nvmeUnit'))
                }
                if ([string]$counters['temp'].status -ne 'available' -and $sv.ContainsKey('temp')) {
                    $counters['temp'] = (New-HealthValue -Value ([string]$sv['temp']) -Source (T 'cd.srcNvme') -Note (T 'cd.nvmeUnit'))
                }
                if ($sv.ContainsKey('media')) {
                    $rec.extras += @{ label = (T 'cd.mediaErr'); value = [string]$sv['media']; source = (T 'cd.srcNvme') }
                }
                if ($sv.ContainsKey('unsafe')) {
                    $rec.extras += @{ label = (T 'cd.unsafe'); value = [string]$sv['unsafe']; source = (T 'cd.srcNvme') }
                }
                # the drive's own data counters: 128 bit counts of 1000 x 512 byte units
                foreach ($pair in @(@('unitsWritten', 'cd.dataWritten'), @('unitsRead', 'cd.dataRead'))) {
                    if (-not $sv.ContainsKey($pair[0])) { continue }
                    $units = 0.0
                    try { $units = [double]$sv[$pair[0]] } catch { $units = 0 }
                    if ($units -le 0) { continue }
                    $tb = ($units * 512000.0) / 1000000000000.0
                    $txt = ''
                    try { $txt = $tb.ToString('0.0') } catch { $txt = [string][math]::Round($tb, 1) }
                    $rec.extras += @{ label = (T $pair[1]); value = ($txt + ' TB'); source = (T 'cd.dataUnit') }
                }
                $rec.paths += @{ name = 'cd.pathNvme'; status = 'ok'; detail = '' }
            } elseif ($null -ne $sv -and $smartPath -eq 'ATA') {
                if ([string]$counters['powerOn'].status -ne 'available' -and $sv.ContainsKey('poh')) {
                    $counters['powerOn'] = (New-HealthValue -Value ([string]$sv['poh']) -Source (T-Fmt 'cd.srcAta' @('9')) -Note (T 'cd.ataUnit'))
                }
                if ($sv.ContainsKey('reallocated')) { $rec.extras += @{ label = (T 'cd.realloc'); value = [string]$sv['reallocated']; source = (T-Fmt 'cd.srcAta' @('5')) } }
                if ($sv.ContainsKey('reportedUncorrectable')) { $rec.extras += @{ label = (T 'cd.reported'); value = [string]$sv['reportedUncorrectable']; source = (T-Fmt 'cd.srcAta' @('187')) } }
                if ($sv.ContainsKey('commandTimeout')) { $rec.extras += @{ label = (T 'cd.cmdTimeout'); value = [string]$sv['commandTimeout']; source = (T-Fmt 'cd.srcAta' @('188')) } }
                if ($sv.ContainsKey('pendingSectors')) { $rec.extras += @{ label = (T 'cd.pending'); value = [string]$sv['pendingSectors']; source = (T-Fmt 'cd.srcAta' @('197')) } }
                if ($sv.ContainsKey('offlineUncorrectable')) { $rec.extras += @{ label = (T 'cd.offlineUnc'); value = [string]$sv['offlineUncorrectable']; source = (T-Fmt 'cd.srcAta' @('198')) } }
                $rec.paths += @{ name = 'cd.pathAta'; status = 'ok'; detail = '' }
            } else {
                $why = ''
                try { $why = [string]$smart.error } catch { $why = '' }
                if (-not $why) { $why = [string]$smart.stage }
                $st = 'blank'
                if ($why) { $st = 'error' }
                $rec.paths += @{ name = 'cd.pathNvme'; status = $st; detail = $why }
                $rec.paths += @{ name = 'cd.pathAta'; status = $st; detail = $why }
            }
            $rec.attempts += ('DeviceIoControl: path ' + $smartPath + $(if ($smart.log) { '; ' + [string]$smart.log } else { '' }))
        } else {
            $rec.attempts += 'DeviceIoControl: not tried, the counters answered'
        }

        $rec['counters'] = $counters
        $rec['smartPath'] = ''
        try { $rec.smartPath = [string]$smart.path } catch { $rec.smartPath = '' }
        try { $rec.temp = [string]$counters['temp'].value } catch { }
        try { $rec.wear = [string]$counters['wear'].value } catch { }
        try { $rec.readErrors = [string]$counters['readErrors'].value } catch { }
        try { $rec.writeErrors = [string]$counters['writeErrors'].value } catch { }
        try { $rec.powerOn = [string]$counters['powerOn'].value } catch { }

        # ---------------- how many of the numbers are still unknown
        $missing = 0
        foreach ($k in @('powerOn', 'readErrors', 'writeErrors')) {
            if ([string]$counters[$k].status -ne 'available') { $missing = $missing + 1 }
        }
        $rec['missing'] = $missing
        # A missing number is only blamed on missing rights when a read actually
        # said so. Otherwise it stays "the drive did not answer", never a guess.
        $rec['needAdmin'] = $false
        if ($missing -gt 0 -and -not $isAdmin) {
            $denied = $false
            if ($counterErr -match '(?i)denied|access|privilege') { $denied = $true }
            if ($null -ne $smart) {
                $sStage = ''
                $sErr = ''
                try { $sStage = [string]$smart.stage } catch { $sStage = '' }
                try { $sErr = [string]$smart.error } catch { $sErr = '' }
                if ($sStage -eq 'open' -and $sErr -eq '5') { $denied = $true }
            }
            $rec.needAdmin = $denied
        }

        # ---------------- the non-elevated attempt, when one was recorded
        $rec['probe'] = ''
        $rec['probeNone'] = $false
        if ($null -ne $probe) {
            if ([bool]$probe.elevated) { $rec.probeNone = $true }
            elseif ($position -eq 0 -and ([int]$probe.disk -lt 0 -or [int]$probe.disk -eq $diskNumber)) {
                $rec['probe'] = (Get-ProbeSummary $probe)
            }
        }

        # how much room is left, which is the first thing a slow PC turns out
        # to be short of
        $rec['freeGb'] = ''
        $rec['freePct'] = -1
        try {
            $vol = $null
            try { $vol = Get-Volume -DriveLetter 'C' -ErrorAction Stop } catch { $vol = $null }
            if ($null -eq $vol) {
                try { $vol = @(Get-Volume -ErrorAction Stop | Where-Object { [string]$_.DriveType -eq 'Fixed' })[0] } catch { $vol = $null }
            }
            if ($null -ne $vol -and [int64]$vol.Size -gt 0) {
                $freeGb = [math]::Round(([double]$vol.SizeRemaining / 1GB), 0)
                $rec.freeGb = [string]$freeGb
                try { $rec.freePct = [int][math]::Round(100.0 * [double]$vol.SizeRemaining / [double]$vol.Size, 0) } catch { $rec.freePct = -1 }
            }
        } catch { $rec.freeGb = '' }

        $w = -1
        $t = -1
        $re = -1
        try { if ($rec.wear -ne '') { $w = [int](($rec.wear) -replace '[^0-9\-]', '') } } catch { $w = -1 }
        try { if ($rec.temp -ne '') { $t = [int](($rec.temp) -replace '[^0-9\-]', '') } } catch { $t = -1 }
        try { if ($rec.readErrors -ne '') { $re = [int64]$rec.readErrors } } catch { $re = -1 }
        if ($rec.health -and $rec.health -ne 'Healthy') { $rec.verdict = 'act' }
        elseif ($w -ge 80 -or $t -ge 70 -or $re -gt 0) { $rec.verdict = 'watch' }
        $null = $out.Add($rec)
    }
    return ,$out
}

function Convert-BatteryUsageXml {
    param([string]$Path)

    # the recent-usage entries of powercfg's XML: each one has Timestamp,
    # Ac (on the charger) and ChargeCapacity in mWh. Shape per the report's
    # own schema: RecentUsage > UsageEntry with those child elements.
    $out = New-Object System.Collections.ArrayList
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return ,$out }
    $doc = $null
    try {
        $doc = New-Object System.Xml.XmlDocument
        $doc.Load($Path)
    } catch { return ,$out }
    $nodes = $null
    try { $nodes = $doc.SelectNodes("//*[local-name()='RecentUsage']/*") } catch { $nodes = $null }
    if ($null -eq $nodes) { return ,$out }
    foreach ($n in $nodes) {
        $when = ''
        $ac = ''
        $cap = ''
        try {
            foreach ($c in $n.ChildNodes) {
                $nm = [string]$c.LocalName
                if ($nm -eq 'Timestamp' -or $nm -eq 'LocalTimestamp') {
                    if (-not $when -or $nm -eq 'Timestamp') { $when = [string]$c.InnerText }
                }
                if ($nm -eq 'Ac') { $ac = [string]$c.InnerText }
                if ($nm -eq 'ChargeCapacity') { $cap = [string]$c.InnerText }
            }
        } catch { }
        if (-not $when) { continue }
        $t = [datetime]::MinValue
        try { $t = [datetime]::Parse($when) } catch { continue }
        $onAc = $false
        if ($ac -eq 'true' -or $ac -eq '1') { $onAc = $true }
        $mwh = 0
        try { $mwh = [int64]$cap } catch { $mwh = 0 }
        $null = $out.Add(@{ time = $t; ac = $onAc; charge = $mwh })
    }
    return ,$out
}

function Get-PowerAtStop {
    param($Usage, $Time)

    # the last usage entry at or before the stop, and not from the day before
    $rec = @{ known = $false; ac = $false; chargePct = -1 }
    if ($null -eq $Usage -or $null -eq $Time) { return $rec }
    $t = [datetime]$Time
    $best = $null
    foreach ($u in @($Usage)) {
        try {
            if ([datetime]$u.time -le $t) {
                if ($null -eq $best -or [datetime]$u.time -gt [datetime]$best.time) { $best = $u }
            }
        } catch { }
    }
    if ($null -eq $best) { return $rec }
    $gap = ($t - [datetime]$best.time).TotalMinutes
    if ($gap -gt 720) { return $rec }
    $rec.known = $true
    $rec.ac = [bool]$best.ac
    $rec.charge = [int64]$best.charge
    return $rec
}

function Get-HealthBattery {
    $rec = @{ present = $false; name = ''; design = 0; full = 0; healthPct = -1; cycles = ''; charge = ''; source = 'powercfg /batteryreport /XML'; status = 'unavailable'; values = @{}; usage = (New-Object System.Collections.ArrayList) }

    if ($script:RenderSampleLists) {
        # a battery this machine does not have, drawn by the real code. The run
        # time is deliberately not a round number: a wrong format shows at once.
        $rec.present = $true
        $rec.name = (T 'sample.battery')
        $rec.design = 100000
        $rec.full = 87000
        $rec.healthPct = 87
        $rec.charge = '61'
        $rec.runTime = '107'
        $rec.values['healthPct'] = (New-HealthValue -Value (T-Fmt 'diag.pct' @('87')) -Source 'sample')
        $rec.values['charge'] = (New-HealthValue -Value (T-Fmt 'diag.pct' @('61')) -Source 'sample')
        Log-Line 'render: the battery is a sample (87% health, 107 minutes left), not this machine'
        return $rec
    }
    $b = @()
    try { $b = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction Stop) } catch { $b = @() }
    if ($b.Count -eq 0) { return $rec }
    $rec.present = $true
    try { $rec.name = [string]$b[0].Name } catch { }
    try { if ($null -ne $b[0].EstimatedChargeRemaining) { $rec.charge = [string]$b[0].EstimatedChargeRemaining } } catch { }
    # Windows reports a run time in minutes, and uses a huge sentinel when it
    # has no estimate. That sentinel is not a number, it is "unknown".
    try {
        $rt = [int64]$b[0].EstimatedRunTime
        if ($rt -gt 0 -and $rt -lt 100000) { $rec.runTime = [string]$rt }
    } catch { }

    $xmlPath = ''
    try { $xmlPath = Join-Path ([System.IO.Path]::GetTempPath()) ('dt-battery-' + [guid]::NewGuid().ToString('N') + '.xml') } catch { $xmlPath = '' }
    if ($xmlPath) {
        try { $null = & powercfg.exe /batteryreport /XML /OUTPUT "$xmlPath" 2>&1 } catch { }
        try {
            if (Test-Path -LiteralPath $xmlPath) {
                $doc = New-Object System.Xml.XmlDocument
                $doc.Load($xmlPath)
                $nodes = $doc.SelectNodes("//*[local-name()='Battery']")
                if ($nodes -and $nodes.Count -gt 0) {
                    foreach ($child in $nodes[0].ChildNodes) {
                        $nm = [string]$child.LocalName
                        if ($nm -eq 'DesignCapacity') { try { $rec.design = [int64]$child.InnerText } catch { } }
                        if ($nm -eq 'FullChargeCapacity') { try { $rec.full = [int64]$child.InnerText } catch { } }
                        if ($nm -eq 'CycleCount') { try { $rec.cycles = [string]$child.InnerText } catch { } }
                    }
                }
            }
        } catch { }
        try {
            if (Test-Path -LiteralPath $xmlPath) {
                try { $rec['usage'] = (Convert-BatteryUsageXml -Path $xmlPath) } catch { $rec['usage'] = (New-Object System.Collections.ArrayList) }
            }
        } catch { }
        try { if (Test-Path -LiteralPath $xmlPath) { Remove-Item -LiteralPath $xmlPath -Force -ErrorAction SilentlyContinue } } catch { }
    }
    if ($rec.design -gt 0 -and $rec.full -gt 0) {
        try { $rec.healthPct = [int][math]::Round((100.0 * [double]$rec.full / [double]$rec.design), 0) } catch { $rec.healthPct = -1 }
    }
    $src = [string]$rec.source
    if ($rec.design -gt 0) { $rec.values['design'] = (New-HealthValue -Value (T-Fmt 'diag.mWh' @([string]$rec.design)) -Source $src) }
    else { $rec.values['design'] = (New-HealthValue -Status 'unavailable' -Source $src -Note (T 'diag.na')) }
    if ($rec.full -gt 0) { $rec.values['full'] = (New-HealthValue -Value (T-Fmt 'diag.mWh' @([string]$rec.full)) -Source $src) }
    else { $rec.values['full'] = (New-HealthValue -Status 'unavailable' -Source $src -Note (T 'diag.na')) }
    if ([int]$rec.healthPct -ge 0) { $rec.values['healthPct'] = (New-HealthValue -Value (T-Fmt 'diag.pct' @([string]$rec.healthPct)) -Source $src) }
    else { $rec.values['healthPct'] = (New-HealthValue -Status 'unavailable' -Source $src -Note (T 'diag.na')) }
    if ([string]$rec.cycles -ne '') { $rec.values['cycles'] = (New-HealthValue -Value ([string]$rec.cycles) -Source $src) }
    else { $rec.values['cycles'] = (New-HealthValue -Status 'unavailable' -Source $src -Note (T 'diag.na')) }
    if ([string]$rec.charge -ne '') { $rec.values['charge'] = (New-HealthValue -Value (T-Fmt 'diag.pct' @([string]$rec.charge)) -Source 'Win32_Battery') }
    else { $rec.values['charge'] = (New-HealthValue -Status 'unavailable' -Source 'Win32_Battery' -Note (T 'diag.na')) }
    if ($rec.design -gt 0 -or $rec.full -gt 0) { $rec.status = 'available' }
    return $rec
}

function Get-HealthMemory {
    $rec = @{ totalGb = 0; slots = 0; modules = New-Object System.Collections.ArrayList; source = 'Win32_PhysicalMemory (CIM)'; status = 'unavailable' }
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $rec.totalGb = [math]::Round(([double]$os.TotalVisibleMemorySize / 1MB), 1)
    } catch { }
    try {
        $arr = @(Get-CimInstance -ClassName Win32_PhysicalMemoryArray -ErrorAction Stop)
        if ($arr.Count -gt 0) { $rec.slots = [int]$arr[0].MemoryDevices }
    } catch { }
    try {
        foreach ($m in @(Get-CimInstance -ClassName Win32_PhysicalMemory -ErrorAction Stop)) {
            $null = $rec.modules.Add(@{
                slot = [string]$m.DeviceLocator
                sizeGb = [math]::Round(([double]$m.Capacity / 1GB), 0)
                speed = [string]$m.Speed
                maker = ([string]$m.Manufacturer).Trim()
                part = ([string]$m.PartNumber).Trim()
            })
        }
    } catch { }
    if ($rec.modules.Count -gt 0) { $rec.status = 'available' }
    return $rec
}

function Get-HealthErrors {
    $rec = @{ days = 7; critical = 0; error = 0; groups = New-Object System.Collections.ArrayList; available = $true; total = 0; source = 'System log, Level 1 and 2'; status = 'available' }
    $ev = @()
    try {
        $start = (Get-Date).AddDays(-7)
        $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Level = 1, 2; StartTime = $start } -MaxEvents 500 -ErrorAction Stop)
    } catch {
        $msg = [string]$_.Exception.Message
        if ($msg -like '*No events were found*') { $ev = @() }
        else { $rec.available = $false; $rec.status = 'error'; $ev = @() }
    }
    $rec.total = $ev.Count
    foreach ($e in $ev) {
        try { if ([int]$e.Level -eq 1) { $rec.critical = $rec.critical + 1 } else { $rec.error = $rec.error + 1 } } catch { }
    }
    $map = @{}
    foreach ($e in $ev) {
        $key = ''
        try { $key = [string]$e.ProviderName + '|' + [string]$e.Id } catch { continue }
        if (-not $map.ContainsKey($key)) {
            $map[$key] = @{ source = [string]$e.ProviderName; id = 0; count = 0; last = $e.TimeCreated; level = 0 }
            try { $map[$key].id = [int]$e.Id } catch { }
            try { $map[$key].level = [int]$e.Level } catch { }
        }
        $map[$key].count = $map[$key].count + 1
        try { if ($e.TimeCreated -gt $map[$key].last) { $map[$key].last = $e.TimeCreated } } catch { }
    }
    $sorted = @($map.Values | Sort-Object -Property @{ Expression = { $_.count }; Descending = $true })
    $i = 0
    foreach ($g in $sorted) {
        if ($i -ge 8) { break }
        $null = $rec.groups.Add($g)
        $i = $i + 1
    }
    return $rec
}

function Get-WuHealthModel {
    # What Windows Update itself recorded. The service state is deliberately not
    # part of this: on Windows 10 and 11 the update services are Manual or
    # Trigger Start and sit stopped on a healthy machine, so a stopped service
    # says nothing about anything.
    param($LastSuccess, [int]$Failures = 0, [int]$Days = 14, $Now = $null)
    if ($null -eq $Now) { $Now = Get-Date }
    $ageDays = -1
    if ($null -ne $LastSuccess) {
        try { $ageDays = [int][math]::Floor(($Now - [datetime]$LastSuccess).TotalDays) } catch { $ageDays = -1 }
        if ($ageDays -lt 0) { $ageDays = 0 }
    }
    $level = 'none'
    if ($ageDays -ge 0 -or $Failures -gt 0) {
        $level = 'ok'
        if ($Failures -ge 3) { $level = 'warn' }
        elseif ($ageDays -gt 30) { $level = 'warn' }
    }
    return @{ level = $level; ageDays = $ageDays; failures = $Failures; days = $Days }
}

function Get-WuAgeText {
    param([int]$AgeDays)
    if ($AgeDays -lt 0) { return (T 'wu.ageUnknown') }
    if ($AgeDays -eq 0) { return (T 'wu.ageToday') }
    if ($AgeDays -eq 1) { return (T 'wu.ageYesterday') }
    return (T-Fmt 'wu.ageDays' @([string]$AgeDays))
}

function Get-WuHealth {
    $last = $null
    $fails = 0
    try {
        $k = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\Results\Detect'
        $v = (Get-ItemProperty -Path $k -Name 'LastSuccessTime' -ErrorAction Stop).LastSuccessTime
        if ($v) { $last = [datetime]$v }
    } catch { $last = $null }
    try {
        $since = (Get-Date).AddDays(-14)
        $ev = Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-WindowsUpdateClient/Operational'; StartTime = $since; Level = 2 } -ErrorAction Stop -MaxEvents 40
        if ($null -ne $ev) { $fails = @($ev).Count }
    } catch { $fails = 0 }
    return (Get-WuHealthModel -LastSuccess $last -Failures $fails -Days 14)
}

function Get-WuHealthText {
    param($Model)
    if ($null -eq $Model) { return (T 'wu.status.none') }
    if ([string]$Model.level -eq 'none') { return (T 'wu.status.none') }
    if ([string]$Model.level -eq 'warn') {
        return (T-Fmt 'wu.status.warn' @([string]$Model.failures, (Get-WuAgeText -AgeDays ([int]$Model.ageDays))))
    }
    return (T-Fmt 'wu.status.ok' @((Get-WuAgeText -AgeDays ([int]$Model.ageDays))))
}

function Get-HealthSystem {
    # Three things a person cannot easily see for themselves: how long the
    # kernel has really been up, whether real-time protection is on, and
    # whether the disk is encrypted. Every value is read or reported unknown.
    $rec = @{
        available = $true
        bootTime = $null
        uptimeHours = -1
        fastStartup = $null
        defender = $null
        bitlocker = $null
        status = 'available'
    }
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $b = $null
        try { $b = [datetime]$os.LastBootUpTime } catch { $b = $null }
        if ($null -ne $b) {
            $rec.bootTime = $b
            try { $rec.uptimeHours = [math]::Round(((Get-Date) - $b).TotalHours, 0) } catch { $rec.uptimeHours = -1 }
        }
    } catch { }

    try {
        $v = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name 'HiberbootEnabled' -ErrorAction Stop).HiberbootEnabled
        $rec.fastStartup = ([int]$v -eq 1)
    } catch { $rec.fastStartup = $null }

    try {
        $mp = Get-MpComputerStatus -ErrorAction Stop
        $rec.defender = [bool]$mp.RealTimeProtectionEnabled
    } catch { $rec.defender = $null }

    try {
        $bl = $null
        try { $bl = Get-BitLockerVolume -MountPoint 'C:' -ErrorAction Stop } catch { $bl = $null }
        if ($null -ne $bl) {
            $st = [string]$bl.ProtectionStatus
            if ($st -eq 'On') { $rec.bitlocker = $true }
            elseif ($st -eq 'Off') { $rec.bitlocker = $false }
        }
    } catch { $rec.bitlocker = $null }

    return $rec
}

function Get-HealthReport {
    $h = @{
        ok = $true
        stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        elevated = (Test-Admin)
        disks = (New-Object System.Collections.ArrayList)
        battery = $null
        memory = $null
        errors = $null
        freezes = $null
        system = $null
    }
    try { $h.system = Get-HealthSystem } catch { $h.system = $null }
    try { $h.disks = Get-HealthDisks -Elevated ([bool]$h.elevated) } catch { $h.disks = (New-Object System.Collections.ArrayList) }
    try { $h.battery = Get-HealthBattery } catch { $h.battery = $null }
    try { $h.memory = Get-HealthMemory } catch { $h.memory = $null }
    try { $h.errors = Get-HealthErrors } catch { $h.errors = $null }
    try { $h.freezes = Get-FreezeReport -Days 14 } catch { $h.freezes = $null }
    return $h
}

function Format-HealthText {
    param($H, $F)

    $L = New-Object System.Collections.ArrayList
    if ($null -eq $H) {
        $null = $L.Add((T 'diag.notAvailable'))
        return $L
    }
    $null = $L.Add((T 'diag.readOnly'))
    if ([bool]$H.elevated) { $null = $L.Add((T 'admin.done')) } else { $null = $L.Add((T 'admin.note')) }
    $null = $L.Add('')

    # ---- disks
    $null = $L.Add('== ' + (T 'diag.disks') + ' ==')
    if ($null -eq $H.disks -or $H.disks.Count -eq 0) {
        $null = $L.Add((T 'diag.noDisks'))
    } else {
        foreach ($d in $H.disks) {
            $null = $L.Add((T-Fmt 'diag.diskLine' @([string]$d.model, [string]$d.media, [string]$d.sizeGb)))
            $null = $L.Add('   ' + (T 'diag.health') + ': ' + (Get-HealthWord ([string]$d.health)))
            $src = 'Get-StorageReliabilityCounter'
            $c = $null
            try { $c = ConvertTo-HealthMap $d.counters } catch { $c = $null }
            if ($null -ne $c -and $c.Count -gt 0) {
                foreach ($pair in @(@('temp', 'diag.temp'), @('wear', 'diag.wear'), @('powerOn', 'diag.powerOn'), @('readErrors', 'diag.readErr'), @('readErrorsUnc', 'diag.readErrUnc'), @('writeErrors', 'diag.writeErr'), @('writeErrorsUnc', 'diag.writeErrUnc'))) {
                    $v = $c[$pair[0]]
                    $line = '   ' + (Format-HealthValue (T $pair[1]) $v)
                    $src = ''
                    try { if ($null -ne $v -and [string]$v.status -eq 'available') { $src = [string]$v.source } } catch { $src = '' }
                    if ($src) { $line = $line + '  (' + $src + ')' }
                    $null = $L.Add((Format-BidiRun $line))
                }
                foreach ($x in @($d.extras)) {
                    if ($null -eq $x) { continue }
                    $null = $L.Add((Format-BidiRun ('   ' + [string]$x.label + ': ' + [string]$x.value + '  (' + [string]$x.source + ')')))
                }
                $missingCount = 0
                foreach ($pair in @(@('powerOn', 'diag.powerOn'), @('readErrors', 'diag.readErr'), @('writeErrors', 'diag.writeErr'))) {
                    $v = $c[$pair[0]]
                    if ($null -eq $v -or [string]$v.status -ne 'available') { $missingCount = $missingCount + 1 }
                }
                if ($missingCount -gt 0) {
                    if ([bool]$d.needAdmin) { $null = $L.Add('   ' + (T 'cd.needAdmin')) }
                    else { $null = $L.Add('   ' + (T 'cd.noSmart')) }
                    $triedParts = New-Object System.Collections.ArrayList
                    foreach ($pp in @($d.paths)) {
                        if ($null -eq $pp) { continue }
                        $stText = (T 'cd.pathBlank')
                        if ([string]$pp.status -eq 'ok') { $stText = (T 'cd.pathOk') }
                        if ([string]$pp.status -eq 'error') { $stText = (T-Fmt 'cd.pathErr' @([string]$pp.detail)) }
                        $null = $triedParts.Add((T ([string]$pp.name)) + ': ' + $stText)
                    }
                    if ($triedParts.Count -gt 0) { $null = $L.Add((Format-BidiRun ('   ' + ((T 'cd.tried') -f (@($triedParts) -join '; '))))) }
                }
                $probeText = ''
                try { $probeText = [string]$d.probe } catch { $probeText = '' }
                if ($probeText) { $null = $L.Add((Format-BidiRun ('   ' + ((T 'cd.probeSame') -f $probeText)))) }
                foreach ($a in @($d.attempts)) { if ([string]$a) { $null = $L.Add((Format-BidiWhole ('   ' + [string]$a))) } }
            } else {
                $null = $L.Add('   ' + (Format-HealthValue (T 'diag.temp') $null))
            }
            $why = (T 'diag.v.okWhy')
            $vname = (T 'diag.v.ok')
            if ([string]$d.verdict -eq 'watch') { $vname = (T 'diag.v.watch'); $why = (T 'diag.v.watchWhy') }
            if ([string]$d.verdict -eq 'act') { $vname = (T 'diag.v.act'); $why = (T 'diag.v.actWhy') }
            $null = $L.Add('   ' + (T 'diag.verdict') + ': ' + $vname + '. ' + $why)
            $null = $L.Add('')
        }
    }

    # ---- battery
    $null = $L.Add('== ' + (T 'diag.battery') + ' ==')
    $b = $H.battery
    if ($null -eq $b -or -not [bool]$b.present) {
        $null = $L.Add((T 'diag.noBattery'))
    } else {
        if ($b.name) { $null = $L.Add([string]$b.name) }
        $bv = $null
        try { $bv = ConvertTo-HealthMap $b.values } catch { $bv = $null }
        if ($null -ne $bv -and $bv.Count -gt 0) {
            $null = $L.Add('   ' + (Format-HealthValue (T 'diag.design') $bv['design']))
            $null = $L.Add('   ' + (Format-HealthValue (T 'diag.full') $bv['full']))
            $null = $L.Add('   ' + (Format-HealthValue (T 'diag.battHealth') $bv['healthPct']))
            $null = $L.Add('   ' + (Format-HealthValue (T 'diag.cycles') $bv['cycles']))
            $null = $L.Add('   ' + (Format-HealthValue (T 'diag.charge') $bv['charge']))
        }
        $why = (T 'diag.battGood')
        if ([int]$b.healthPct -ge 0 -and [int]$b.healthPct -lt 80) { $why = (T 'diag.battWatch') }
        if ([int]$b.healthPct -ge 0 -and [int]$b.healthPct -lt 60) { $why = (T 'diag.battBad') }
        $null = $L.Add('   ' + $why)
    }
    $null = $L.Add('')

    # ---- memory
    $null = $L.Add('== ' + (T 'diag.memory') + ' ==')
    $m = $H.memory
    if ($null -ne $m) {
        $null = $L.Add((T-Fmt 'diag.memTotal' @([string]$m.totalGb, [string]$m.modules.Count, [string]$m.slots)))
        foreach ($mod in $m.modules) {
            $null = $L.Add('   ' + (T-Fmt 'diag.memModule' @([string]$mod.slot, [string]$mod.sizeGb, [string]$mod.speed, [string]$mod.maker, [string]$mod.part)))
        }
        $null = $L.Add('   ' + (T 'diag.memNote'))
    }
    $null = $L.Add('')

    # ---- system errors
    $null = $L.Add('== ' + (T 'diag.errors') + ' ==')
    $e = $H.errors
    if ($null -eq $e) {
        $null = $L.Add((T 'diag.notAvailable'))
    } elseif ([int]$e.critical -eq 0 -and [int]$e.error -eq 0) {
        $null = $L.Add((T 'diag.errNone'))
    } else {
        $null = $L.Add((T-Fmt 'diag.errCount' @([string]$e.critical, [string]$e.error)))
        foreach ($g in $e.groups) {
            $when = ''
            try { $when = ([datetime]$g.last).ToString('yyyy-MM-dd HH:mm') } catch { $when = '' }
            $null = $L.Add('   ' + (T-Fmt 'diag.errGroup' @([string]$g.source, [string]$g.id, [string]$g.count, $when)))
            $note = Get-ErrorNote ([int]$g.id)
            if ($note) { $null = $L.Add('      ' + $note) }
        }
    }
    $null = $L.Add('')

    # ---- freezes and crashes
    $fr = $F
    if ($null -eq $fr) { try { $fr = $H.freezes } catch { $fr = $null } }
    $days = 14
    if ($null -ne $fr) { try { $days = [int]$fr.days } catch { $days = 14 } }
    $null = $L.Add((T-Fmt 'frz.section' @((T 'frz.title'), [string]$days)))
    if ($null -eq $fr) {
        $null = $L.Add((T 'diag.notAvailable'))
    } else {
        $null = $L.Add((T-Fmt 'frz.source' @([string]$days)))
        $eps = $null
        try { $eps = $fr.episodes } catch { $eps = $null }
        if ($null -eq $eps -or $eps.Count -eq 0) {
            $null = $L.Add((T-Fmt 'frz.none' @([string]$days)))
        } else {
            $null = $L.Add((T-Fmt 'frz.count' @([string]$eps.Count, [string]$days)))
            foreach ($ep in $eps) {
                $when = ''
                try { $when = ([datetime]$ep.time).ToString('yyyy-MM-dd HH:mm') } catch { $when = '' }
                $null = $L.Add('')
                $null = $L.Add('   ' + $when + '   ' + (Get-FreezeCauseText $ep))
                if ([string]$ep.cause -eq 'bugcheck') {
                    $meaning = Get-BugCheckMeaning ([int64]$ep.bugcheck)
                    if ($meaning) { $null = $L.Add('      ' + $meaning) }
                }
                if ([string]$ep.what) { $null = $L.Add('      ' + (T 'frz.evidence') + ': ' + [string]$ep.what) }
            }
        }
    }
    return $L
}


# =====================================================================
# Every number the tool shows carries its own status and source, so a
# value that Windows did not give is never shown as a number.
# =====================================================================
function ConvertTo-HealthMap {
    param($Obj)
    $h = @{}
    if ($null -eq $Obj) { return $h }
    if ($Obj -is [hashtable]) { return $Obj }
    try {
        foreach ($p in $Obj.PSObject.Properties) { $h[[string]$p.Name] = $p.Value }
    } catch { }
    return $h
}

function New-HealthValue {
    param($Value = '', [string]$Status = 'available', [string]$Source = '', [string]$Note = '')
    return @{ value = $Value; status = $Status; source = $Source; note = $Note }
}

function Get-StatusWord {
    param([string]$Status)
    if ($Status -eq 'unsupported') { return (T 'st.unsupported') }
    if ($Status -eq 'unavailable') { return (T 'st.unavailable') }
    if ($Status -eq 'permission') { return (T 'st.permission') }
    if ($Status -eq 'error') { return (T 'st.error') }
    return (T 'st.available')
}

function Format-HealthValue {
    param([string]$Label, $V)
    if ($null -eq $V) { return ($Label + ': ' + (T 'st.noValue') + ' [' + (Get-StatusWord 'unavailable') + ']') }
    $st = [string]$V.status
    if ($st -eq 'available' -and [string]$V.value -ne '') { return ($Label + ': ' + [string]$V.value) }
    $why = [string]$V.note
    if (-not $why) { $why = (T 'st.noValue') }
    return ($Label + ': ' + $why + ' [' + (Get-StatusWord $st) + ']')
}

# =====================================================================
# Freezes and crashes: what Windows itself recorded.
# A cause is named only when the records point at it. When they do not,
# the report says so instead of guessing.
# =====================================================================
function Get-BugCheckName {
    param([int64]$Code)
    $e = $script:BugChecks[$Code]
    if ($null -eq $e) { return '' }
    return [string]$e.name
}

function Get-BugCheckMeaning {
    param([int64]$Code)
    $e = $script:BugChecks[$Code]
    if ($null -eq $e) { return '' }
    return [string]$e[$script:Lang]
}

function Get-FreezeProviderKey {
    param([string]$Name)
    $n = ([string]$Name).Trim().ToLowerInvariant()
    if ($n.StartsWith('microsoft-windows-')) { $n = $n.Substring(18) }
    return $n
}

# The one place that decides whether an event is a freeze record.
# Provider plus ID, never the ID alone: the same number is written by
# unrelated parts of Windows, and matching on it invents hardware faults.
function Test-FreezeMatch {
    param([string]$Provider, [int]$Id)

    $p = Get-FreezeProviderKey $Provider
    if ($p -eq 'disk') {
        # disk 7 bad block, 11 controller error, 51 paging error, 153 retried io
        if (@(7, 11, 51, 153) -contains $Id) { return 'disk' }
        return ''
    }
    if ($p -eq 'storahci' -or $p -eq 'stornvme' -or $p -eq 'nvme') {
        # 129: a reset was issued to the device
        if ($Id -eq 129) { return 'disk' }
        return ''
    }
    if ($p -eq 'whea-logger') {
        if (@(17, 18, 19) -contains $Id) { return 'whea' }
        return ''
    }
    if ($p -eq 'display') {
        if ($Id -eq 4101) { return 'tdr' }
        return ''
    }
    if ($p -eq 'kernel-power') {
        if ($Id -eq 41) { return 'power' }
        return ''
    }
    if ($p -eq 'eventlog') {
        if ($Id -eq 6008) { return 'power' }
        return ''
    }
    if ($p -eq 'wer-systemerrorreporting') {
        # the only 1001 that carries a stop code
        if ($Id -eq 1001) { return 'bugcheck' }
        return ''
    }
    if ($p -eq 'application hang') {
        if ($Id -eq 1002) { return 'apphang' }
        return ''
    }
    return ''
}

function Convert-FreezeEvent {
    param($Event)

    $rec = @{
        time = (Get-Date)
        id = 0
        source = ''
        level = 0
        kind = ''
        bugcheck = -1
        param1 = ''
        app = ''
        detail = ''
    }
    try { $rec.time = [datetime]$Event.TimeCreated } catch { $rec.time = Get-Date }
    try { $rec.id = [int]$Event.Id } catch { $rec.id = 0 }
    try { $rec.source = [string]$Event.ProviderName } catch { $rec.source = '' }
    try { $rec.level = [int]$Event.Level } catch { $rec.level = 0 }
    try { $rec.kind = Test-FreezeMatch -Provider ([string]$rec.source) -Id ([int]$rec.id) } catch { $rec.kind = '' }

    $msg = ''
    try { $msg = [string]$Event.Message } catch { $msg = '' }

    # only the crash records carry a stop code: WER 1001, and Kernel-Power 41
    # which repeats it in its first field. No other event's first field is a code.
    if ($rec.kind -eq 'bugcheck' -or $rec.kind -eq 'power') {
        $props = @()
        try { $props = @($Event.Properties) } catch { $props = @() }
        if ($props.Count -gt 0) {
            try { $rec.bugcheck = [int64]$props[0].Value } catch { $rec.bugcheck = -1 }
        }
        if ($props.Count -gt 1) {
            try { $rec.param1 = ([string]$props[1].Value).Trim() } catch { $rec.param1 = '' }
        }
    }

    # 4101: "Display driver nvlddmkm stopped responding and has successfully recovered."
    if ($rec.kind -eq 'tdr') {
        $m = [regex]::Match($msg, 'Display driver (\S+)')
        if ($m.Success) { $rec.detail = $m.Groups[1].Value }
    }

    # 1002: the program that stopped responding
    if ($rec.kind -eq 'apphang') {
        $props = @()
        try { $props = @($Event.Properties) } catch { $props = @() }
        if ($props.Count -gt 0) {
            try { $rec.app = ([string]$props[0].Value).Trim() } catch { $rec.app = '' }
        }
        if (-not $rec.app) {
            $m = [regex]::Match($msg, 'The program (\S+)')
            if ($m.Success) { $rec.app = $m.Groups[1].Value }
        }
    }

    if (-not $rec.detail) {
        try { $rec.detail = (Get-OneLine $msg) } catch { $rec.detail = '' }
    }
    if ($rec.detail.Length -gt 220) { $rec.detail = $rec.detail.Substring(0, 220) + '...' }
    return $rec
}

function Get-FreezeEvents {
    param([int]$Days = 14)

    $out = New-Object System.Collections.ArrayList
    $start = (Get-Date).AddDays(-1 * $Days)

    # the query is deliberately wide: the ID list alone would drag in unrelated
    # events, so every candidate is then put through Test-FreezeMatch, which
    # needs the provider as well.
    $sysIds = @(41, 1001, 4101, 6008, 7, 11, 51, 129, 153, 17, 18, 19)
    $ev = @()
    try { $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = $sysIds; StartTime = $start } -MaxEvents 800 -ErrorAction Stop) } catch { $ev = @() }
    foreach ($e in $ev) {
        try {
            $rec = Convert-FreezeEvent $e
            if ($rec.kind) { $null = $out.Add($rec) }
        } catch { }
    }

    $ev2 = @()
    try { $ev2 = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Id = 1002; StartTime = $start } -MaxEvents 100 -ErrorAction Stop) } catch { $ev2 = @() }
    foreach ($e in $ev2) {
        try {
            $rec = Convert-FreezeEvent $e
            if ($rec.kind) { $null = $out.Add($rec) }
        } catch { }
    }

    return ,$out
}

function Group-FreezeEpisodes {
    param($Events, [int]$WindowMinutes = 3)

    $episodes = New-Object System.Collections.ArrayList
    if ($null -eq $Events) { return ,$episodes }
    $sorted = @($Events | Sort-Object -Property @{ Expression = { $_.time } })
    if ($sorted.Count -eq 0) { return ,$episodes }

    $current = $null
    foreach ($e in $sorted) {
        $t = [datetime]$e.time
        if ($null -eq $current -or (($t - [datetime]$current.time).TotalMinutes -gt $WindowMinutes)) {
            if ($null -ne $current) { $null = $episodes.Add($current) }
            $current = @{ time = $t; events = (New-Object System.Collections.ArrayList) }
        }
        $null = $current.events.Add($e)
        # keep the earliest time in the group
        if ($t -lt [datetime]$current.time) { $current.time = $t }
    }
    if ($null -ne $current) { $null = $episodes.Add($current) }

    $result = New-Object System.Collections.ArrayList
    foreach ($ep in $episodes) {
        # a record that reached here without its kind is put through the same
        # provider plus id test, so grouping can never fall back to the number alone
        foreach ($e in $ep.events) {
            if (-not [string]$e.kind) {
                $k = ''
                try { $k = Test-FreezeMatch -Provider ([string]$e.source) -Id ([int]$e.id) } catch { $k = '' }
                try { $e.kind = $k } catch { }
            }
        }
        $kinds = @($ep.events | ForEach-Object { [string]$_.kind })
        $cause = 'unknown'
        $arg = ''
        $bc = -1
        $app = ''
        $driver = ''

        foreach ($e in $ep.events) {
            if ([string]$e.kind -eq 'bugcheck' -and [int64]$e.bugcheck -gt 0) { $bc = [int64]$e.bugcheck }
            if ([string]$e.kind -eq 'power' -and [int64]$e.bugcheck -gt 0 -and $bc -le 0) { $bc = [int64]$e.bugcheck }
            if ([string]$e.kind -eq 'tdr' -and -not $driver) { $driver = [string]$e.detail }
            if ([string]$e.kind -eq 'apphang' -and -not $app) { $app = [string]$e.app }
        }

        $hasStop = ($kinds -contains 'power')
        $hasTdr = ($kinds -contains 'tdr')

        if ($bc -gt 0) {
            $cause = 'bugcheck'
        } elseif ($hasTdr -and $hasStop) {
            $cause = 'tdrpower'
        } elseif ($hasTdr) {
            $cause = 'tdr'
        } elseif ($kinds -contains 'disk') {
            $cause = 'disk'
        } elseif ($kinds -contains 'whea') {
            $cause = 'whea'
        } elseif ($app) {
            $cause = 'apphang'
            $arg = $app
        } elseif ($hasStop) {
            # the PC went off with nothing written down: the case a person feels
            $cause = 'unexpected'
        }

        $what = New-Object System.Collections.ArrayList
        foreach ($e in $ep.events) {
            $null = $what.Add((T-Fmt 'frz.ev' @([string]$e.id, [string]$e.source)))
        }

        $null = $result.Add(@{
            time    = $ep.time
            cause   = $cause
            bugcheck = $bc
            arg     = $arg
            driver  = $driver
            count   = $ep.events.Count
            what    = ($what -join '; ')
            events  = $ep.events
        })
    }
    return ,$result
}

function Get-FreezeCauseText {
    param($Episode)
    $cause = [string]$Episode.cause
    if ($cause -eq 'bugcheck') {
        $bc = [int64]$Episode.bugcheck
        $name = Get-BugCheckName $bc
        if (-not $name) { $name = (T 'rep.unknown') }
        return (T-Fmt 'frz.cause.bugcheck' @(('0x' + $bc.ToString('X')), $name))
    }
    if ($cause -eq 'tdr') {
        $txt = (T 'frz.cause.tdr')
        if ($Episode.driver) { $txt = $txt + ' (' + (T-Fmt 'frz.tdrDriver' @([string]$Episode.driver)) + ')' }
        return $txt
    }
    if ($cause -eq 'tdrpower') {
        $txt = (T 'frz.cause.tdrpower')
        if ($Episode.driver) { $txt = $txt + ' (' + (T-Fmt 'frz.tdrDriver' @([string]$Episode.driver)) + ')' }
        return $txt
    }
    if ($cause -eq 'disk') { return (T 'frz.cause.disk') }
    if ($cause -eq 'whea') { return (T 'frz.cause.whea') }
    if ($cause -eq 'apphang') { return (T-Fmt 'frz.cause.apphang' @([string]$Episode.arg)) }
    if ($cause -eq 'power') { return (T 'frz.cause.power') }
    if ($cause -eq 'unexpected') { return (T 'frz.cause.unexpected') }
    return (T 'frz.cause.unknown')
}

function Get-FreezeReport {
    param([int]$Days = 14)
    $rec = @{ ok = $true; days = $Days; episodes = (New-Object System.Collections.ArrayList); events = 0; available = $true }
    $ev = New-Object System.Collections.ArrayList
    try { $ev = Get-FreezeEvents -Days $Days } catch { $rec.available = $false; $ev = (New-Object System.Collections.ArrayList) }
    $rec.events = $ev.Count
    try { $rec.episodes = Group-FreezeEpisodes -Events $ev } catch { $rec.episodes = (New-Object System.Collections.ArrayList) }
    return $rec
}

function Format-TableCell {
    param($Text)
    $t = [string]$Text
    if (-not (Test-ArabicMode)) { return (Html-Text $t) }
    if ([regex]::IsMatch($t, '[\u0600-\u06FF]')) { return ('<span class="rtl">' + (Html-Text $t) + '</span>') }
    if ([regex]::IsMatch($t, '[A-Za-z0-9]')) { return ('<span class="ltr">' + (Html-Text $t) + '</span>') }
    return (Html-Text $t)
}


# =====================================================================
# The health view, as content. One structure, drawn by the window and by
# the report, so both say exactly the same thing.
# A value that Windows did not report is "none", never a problem.
# =====================================================================
function New-HealthCard {
    param([string]$Key, [string]$Icon, [string]$Title, [string]$Level, [string]$Chip, $Metrics, $Lines, $Details, [string]$Source, $Groups = $null, $Technical = $null, $Action = $null, $Actions = $null)
    if ($null -eq $Metrics) { $Metrics = @() }
    if ($null -eq $Lines) { $Lines = @() }
    if ($null -eq $Details) { $Details = @() }
    # A pane with groups is also flattened into plain lines, so a surface that
    # only knows how to draw a list still reads in the right order.
    if ($null -ne $Groups -and @($Groups).Count -gt 0 -and @($Details).Count -eq 0) {
        $flat = New-Object System.Collections.ArrayList
        foreach ($g in @($Groups)) {
            $null = $flat.Add([string]$g.title)
            foreach ($r in @($g.rows)) { $null = $flat.Add('    ' + [string]$r.label + ': ' + [string]$r.value) }
        }
        $Details = @($flat)
    }
    return @{
        key = $Key; icon = $Icon; title = $Title; level = $Level; chip = $Chip
        metrics = $Metrics; lines = $Lines; details = $Details; source = $Source
        groups = $Groups; technical = $Technical; action = $Action
        actions = @(@($Action) + @($Actions) | Where-Object { $null -ne $_ })
    }
}

function Get-MetricLevelRank {
    param([string]$Level)
    if ($Level -eq 'bad') { return 3 }
    if ($Level -eq 'warn') { return 2 }
    if ($Level -eq 'ok') { return 1 }
    return 0
}

function Get-WorstLevel {
    param($Levels)
    $best = 'none'
    $rank = 0
    foreach ($l in @($Levels)) {
        $r = Get-MetricLevelRank ([string]$l)
        if ($r -gt $rank) { $rank = $r; $best = [string]$l }
    }
    return $best
}

function New-Metric {
    param([string]$Value, [string]$Unit, [string]$Label, [double]$Pct = -1, [string]$Level = 'ok')
    return @{ value = $Value; unit = $Unit; label = $Label; pct = $Pct; level = $Level }
}

function Get-SnapshotPath {
    $dir = ''
    try { $dir = [string]$S['OutDir'] } catch { $dir = '' }
    if (-not $dir) { return '' }
    return (Join-Path $dir 'pc-care-last-check.json')
}

function New-CheckSnapshot {
    # the small facts worth comparing next time. Nothing personal, nothing that
    # is not already on the screen.
    param($H, $F, $M)
    $snap = [ordered]@{}
    $snap['version'] = [string]$ScriptVersion
    $snap['stamp'] = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')

    $hp = $null
    try { if ($null -ne $H.battery -and [int]$H.battery.healthPct -ge 0) { $hp = [int]$H.battery.healthPct } } catch { $hp = $null }
    $snap['batteryHealth'] = $hp

    $freeGb = $null
    try {
        foreach ($d in @($H.disks)) {
            if ([string]$d.freeGb) { $freeGb = [int][double]$d.freeGb; break }
        }
    } catch { $freeGb = $null }
    $snap['freeGb'] = $freeGb

    $newest = $null
    $n = 0
    try {
        $eps = @($F.episodes)
        $n = $eps.Count
        foreach ($e in $eps) {
            try {
                $t = [datetime]$e.time
                if ($null -eq $newest -or $t -gt $newest) { $newest = $t }
            } catch { }
        }
    } catch { }
    $snap['freezeCount'] = $n
    $snap['freezeNewest'] = $(if ($null -ne $newest) { $newest.ToString('yyyy-MM-dd HH:mm:ss') } else { $null })

    $media = $null
    try {
        $c = $null
        foreach ($d in @($H.disks)) { if ($null -ne $d.counters) { $c = $d.counters; break } }
        if ($null -ne $c -and $null -ne $c['mediaErrors'] -and [string]$c['mediaErrors'].status -eq 'available') { $media = [int64]$c['mediaErrors'].value }
    } catch { $media = $null }
    $snap['mediaErrors'] = $media

    $snap['defender'] = $null
    $snap['bitlocker'] = $null
    try { if ($null -ne $H.system -and $null -ne $H.system.defender) { $snap['defender'] = [bool]$H.system.defender } } catch { }
    try { if ($null -ne $H.system -and $null -ne $H.system.bitlocker) { $snap['bitlocker'] = [bool]$H.system.bitlocker } } catch { }

    $path = Get-SnapshotPath
    if (-not $path) { return $null }
    try {
        $json = ($snap | ConvertTo-Json -Depth 4)
        [System.IO.File]::WriteAllText($path, $json, (New-Object System.Text.UTF8Encoding($false)))
        return $path
    } catch {
        Log-Line ('snapshot: could not be written: ' + $_.Exception.Message)
        return $null
    }
}

function Get-CheckDiff {
    # what changed since the last check, and only what a person would care about.
    # A value that wobbled by a unit is not news and is not mentioned.
    param($H, $F, $M)
    $d = @{ hasPrev = $false; battery = ''; free = ''; crashes = ''; media = ''; security = '' }
    $path = Get-SnapshotPath
    if (-not $path) { return $d }
    if (-not (Test-Path -LiteralPath $path)) { return $d }
    $old = $null
    try { $old = (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json) } catch { return $d }
    if ($null -eq $old) { return $d }
    $d.hasPrev = $true

    # battery health: three points or more, because a single point is noise
    $hp = $null
    try { if ($null -ne $H.battery -and [int]$H.battery.healthPct -ge 0) { $hp = [int]$H.battery.healthPct } } catch { $hp = $null }
    $oldHp = $null
    try { if ($null -ne $old.batteryHealth) { $oldHp = [int]$old.batteryHealth } } catch { $oldHp = $null }
    if ($null -ne $hp -and $null -ne $oldHp -and [math]::Abs($hp - $oldHp) -ge 3) {
        if ($hp -lt $oldHp) { $d.battery = (T-Fmt 'snap.batt' @([string]$oldHp, [string]$hp)) }
        else { $d.battery = (T-Fmt 'snap.battUp' @([string]$oldHp, [string]$hp)) }
    }

    # free space: five gigabytes or more
    $freeGb = $null
    try { foreach ($dk in @($H.disks)) { if ([string]$dk.freeGb) { $freeGb = [int][double]$dk.freeGb; break } } } catch { $freeGb = $null }
    $oldFree = $null
    try { if ($null -ne $old.freeGb) { $oldFree = [int]$old.freeGb } } catch { $oldFree = $null }
    if ($null -ne $freeGb -and $null -ne $oldFree -and [math]::Abs($freeGb - $oldFree) -ge 5) {
        $delta = [math]::Abs($freeGb - $oldFree)
        if ($freeGb -lt $oldFree) { $d.free = (T-Fmt 'snap.freeDown' @([string]$delta)) }
        else { $d.free = (T-Fmt 'snap.freeUp' @([string]$delta)) }
    }

    # crashes: any episode newer than the newest one we recorded last time
    $oldNewest = $null
    try { if ($old.freezeNewest) { $oldNewest = [datetime]$old.freezeNewest } } catch { $oldNewest = $null }
    if ($null -ne $oldNewest) {
        $newOnes = New-Object System.Collections.ArrayList
        try {
            foreach ($e in @($F.episodes)) {
                try { if ([datetime]$e.time -gt $oldNewest) { $null = $newOnes.Add($e) } } catch { }
            }
        } catch { }
        if ($newOnes.Count -gt 0) {
            $lastOne = $null
            foreach ($e in $newOnes) {
                try { $t = [datetime]$e.time; if ($null -eq $lastOne -or $t -gt $lastOne) { $lastOne = $t } } catch { }
            }
            $whenText = ''
            if ($null -ne $lastOne) {
                $whenText = $lastOne.ToString('dd MMM')
                if (Test-ArabicMode) { $whenText = $lastOne.ToString('dd/MM') }
            }
            if ($newOnes.Count -eq 1) { $d.crashes = (T-Fmt 'snap.crashOne' @($whenText)) }
            else { $d.crashes = (T-Fmt 'snap.crashMany' @([string]$newOnes.Count, $whenText)) }
        }
    }

    # media errors: only when the drive reports them and the number grew
    $media = $null
    try {
        $c = $null
        foreach ($dk in @($H.disks)) { if ($null -ne $dk.counters) { $c = $dk.counters; break } }
        if ($null -ne $c -and $null -ne $c['mediaErrors'] -and [string]$c['mediaErrors'].status -eq 'available') { $media = [int64]$c['mediaErrors'].value }
    } catch { $media = $null }
    $oldMedia = $null
    try { if ($null -ne $old.mediaErrors) { $oldMedia = [int64]$old.mediaErrors } } catch { $oldMedia = $null }
    if ($null -ne $media -and $null -ne $oldMedia -and $media -gt $oldMedia) {
        $d.media = (T-Fmt 'snap.media' @([string]($media - $oldMedia)))
    }

    # the two security facts, only when they actually flipped
    $def = $null
    $bl = $null
    try { if ($null -ne $H.system -and $null -ne $H.system.defender) { $def = [bool]$H.system.defender } } catch { }
    try { if ($null -ne $H.system -and $null -ne $H.system.bitlocker) { $bl = [bool]$H.system.bitlocker } } catch { }
    $oldDef = $null
    $oldBl = $null
    try { if ($null -ne $old.defender) { $oldDef = [bool]$old.defender } } catch { }
    try { if ($null -ne $old.bitlocker) { $oldBl = [bool]$old.bitlocker } } catch { }
    if ($null -ne $def -and $null -ne $oldDef -and $def -ne $oldDef) {
        if (-not $def) { $d.security = (T 'snap.defOff') } else { $d.security = (T 'snap.defOn') }
    } elseif ($null -ne $bl -and $null -ne $oldBl -and $bl -ne $oldBl) {
        if ($bl) { $d.security = (T 'snap.blOn') } else { $d.security = (T 'snap.blOff') }
    }

    return $d
}

function Update-CheckSnapshot {
    # read the last one, compare, then replace it: in that order, or the diff
    # would always be empty
    param($H, $F, $M)
    try {
        $diff = Get-CheckDiff -H $H -F $F -M $M
        $S['CheckDiff'] = $diff
        $null = New-CheckSnapshot -H $H -F $F -M $M
    } catch {
        Log-Line ('snapshot: ' + $_.Exception.Message)
    }
}

function Get-StartupApps {
    # what starts with the machine, read only. Never a switch.
    $items = New-Object System.Collections.ArrayList
    $ok = $false
    if ($script:RenderMode -and $script:RenderSampleLists) {
        # four entries through the real drawing path: two that start with the
        # machine, two that were turned off, each with a publisher
        $sample = @(
            @{ name = (T 'sample.start1'); publisher = 'Contoso Ltd'; enabled = $true },
            @{ name = (T 'sample.start2'); publisher = 'Fabrikam Inc'; enabled = $false },
            @{ name = (T 'sample.start3'); publisher = 'Northwind Traders'; enabled = $true },
            @{ name = (T 'sample.start4'); publisher = ''; enabled = $false }
        )
        Log-Line 'render: the startup list is four samples (two on, two off), not this machine'
        return @{ ok = $true; count = @($sample).Count; items = @($sample) }
    }
    foreach ($k in @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Run',
                     'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run',
                     'HKLM:\Software\Wow6432Node\Microsoft\Windows\CurrentVersion\Run')) {
        try {
            $p = Get-ItemProperty -Path $k -ErrorAction Stop
            $ok = $true
            foreach ($pr in @($p.PSObject.Properties)) {
                if ([string]$pr.Name -like 'PS*') { continue }
                $null = $items.Add([pscustomobject]@{ name = [string]$pr.Name; command = [string]$pr.Value; where = $k })
            }
        } catch { }
    }
    foreach ($folder in @([Environment]::GetFolderPath('Startup'), [Environment]::GetFolderPath('CommonStartup'))) {
        try {
            if (-not $folder) { continue }
            if (-not (Test-Path -LiteralPath $folder)) { continue }
            $ok = $true
            foreach ($f in @(Get-ChildItem -LiteralPath $folder -ErrorAction SilentlyContinue)) {
                if ([string]$f.Name -eq 'desktop.ini') { continue }
                $null = $items.Add([pscustomobject]@{ name = [string]$f.Name; command = [string]$f.FullName; where = $folder })
            }
        } catch { }
    }
    # Whether each one is enabled lives in StartupApproved, not in Run: the
    # first byte of the value is even when it starts with Windows and odd when
    # it was turned off in Task Manager.
    $approved = @{}
    $pairs = @(
        @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Run', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'),
        @('HKLM:\Software\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'),
        @('HKLM:\Software\Wow6432Node\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32')
    )
    foreach ($pair in $pairs) {
        try {
            $p = Get-ItemProperty -Path ([string]$pair[1]) -ErrorAction Stop
            foreach ($pr in @($p.PSObject.Properties)) {
                if ([string]$pr.Name -like 'PS*') { continue }
                $bytes = $null
                try { $bytes = [byte[]]$pr.Value } catch { $bytes = $null }
                $on = $true
                if ($bytes -and $bytes.Count -gt 0) { if (($bytes[0] % 2) -eq 1) { $on = $false } }
                $approved[([string]$pair[0] + '|' + [string]$pr.Name)] = $on
            }
        } catch { }
    }
    $out = @()
    foreach ($it in @($items)) {
        $on = $true
        try {
            $key = ([string]$it.where + '|' + [string]$it.name)
            if ($approved.ContainsKey($key)) { $on = [bool]$approved[$key] }
        } catch { $on = $true }
        # the publisher is the one Windows records on the file, when the command
        # names a file that still exists
        $pub = ''
        try {
            $cmd = [string]$it.command
            $exe = ''
            if ($cmd -match '^\s*"([^"]+\.exe)"') { $exe = $matches[1] }
            elseif ($cmd -match '^\s*([^\s]+\.exe)') { $exe = $matches[1] }
            if ($exe -and (Test-Path -LiteralPath $exe)) {
                $vi = (Get-Item -LiteralPath $exe -ErrorAction Stop).VersionInfo
                if ($vi -and $vi.CompanyName) { $pub = [string]$vi.CompanyName }
            }
        } catch { $pub = '' }
        $out = $out + @{ name = [string]$it.name; publisher = $pub; enabled = $on }
    }
    return @{ ok = $ok; count = @($out).Count; items = @($out) }
}

function Get-HealthModel {
    param($H, $F, $M)
    # what changed since the last check, if this run compared one
    $checkDiff = $null
    try { $checkDiff = $S['CheckDiff'] } catch { $checkDiff = $null }

    $cards = New-Object System.Collections.ArrayList
    $stampText = ''
    try { $stampText = ([datetime]::Parse([string]$H.stamp)).ToString('HH:mm') } catch { $stampText = (Get-Date).ToString('HH:mm') }
    if (-not $stampText) { $stampText = (Get-Date).ToString('HH:mm') }

    # ---------------- disks
    $diskLevel = 'none'
    $diskChip = (T 'vd.chip.none')
    $diskMetrics = New-Object System.Collections.ArrayList
    $diskAction = $null
    $diskLines = New-Object System.Collections.ArrayList
    $diskDetails = New-Object System.Collections.ArrayList
    $disks = $null
    try { $disks = $H.disks } catch { $disks = $null }
    if ($null -ne $disks -and $disks.Count -gt 0) {
        $diskLevel = 'ok'
        $d = $disks[0]
        $diskName = [string]$d.model
        if ([string]$d.media) { $diskName = $diskName + '  ·  ' + [string]$d.media }
        if ($diskName) { $null = $diskLines.Add($diskName) }
        $c = $null
        try { $c = ConvertTo-HealthMap $d.counters } catch { $c = $null }
        $null = $diskMetrics.Add((New-Metric -Value ([string]$d.sizeGb) -Unit (T 'cd.gb') -Label (T 'cd.capacity')))
        $freeGb = ''
        try { $freeGb = [string]$d.freeGb } catch { $freeGb = '' }
        $freePct = -1
        try { $freePct = [int]$d.freePct } catch { $freePct = -1 }
        if ($freeGb) {
            $null = $diskMetrics.Add((New-Metric -Value $freeGb -Unit (T 'cd.gb') -Label (T 'cd.free') -Pct $freePct))
            if ($freePct -ge 0 -and $freePct -lt 10) {
                $null = $diskLines.Add((T-Fmt 'cd.freeLowPct' @([string]$freePct)))
                if ($diskLevel -eq 'ok') { $diskLevel = 'warn' }
                $diskAction = @{ key = 'freespace'; label = (T 'act.free'); why = (T 'act.freeWhy') }
            } elseif ([double]$freeGb -lt 10) {
                $null = $diskLines.Add((T-Fmt 'cd.freeLow' @($freeGb)))
                if ($diskLevel -eq 'ok') { $diskLevel = 'warn' }
                $diskAction = @{ key = 'freespace'; label = (T 'act.free'); why = (T 'act.freeWhy') }
            }
        }
        $healthWord = Get-HealthWord ([string]$d.health)
        $null = $diskMetrics.Add((New-Metric -Value $healthWord -Unit '' -Label (T 'cd.health')))
        if ($null -ne $c -and $null -ne $c['powerOn'] -and [string]$c['powerOn'].status -eq 'available') {
            $null = $diskMetrics.Add((New-Metric -Value ([string]$c['powerOn'].value) -Unit (T 'cd.hours') -Label (T 'cd.powerOn')))
        }
        if ($null -ne $c -and [string]$c['temp'].status -eq 'available') {
            $null = $diskMetrics.Add((New-Metric -Value ([string]$c['temp'].value) -Unit (T 'cd.celsius') -Label (T 'cd.temp')))
        }
        if ($null -ne $c -and [string]$c['wear'].status -eq 'available') {
            $wearNum = 0.0
            try { $wearNum = [double](([string]$c['wear'].value) -replace '[^0-9\.]', '') } catch { $wearNum = 0 }
            # wear runs the other way from free space: a full bar is a worn-out
            # disk, so it has to be coloured by the number, not left looking good
            if ([int]$script:RenderWear -ge 0) {
                # a photograph of a number this machine does not have. It says so
                # on the card and in the log, and it exists only in render mode.
                $wearNum = [double]$script:RenderWear
                # the printed number and the "From Windows" line read this same
                # counter, so a forced value has to replace it: a red 92% bar
                # beside a printed 0% is a picture that argues with itself
                $c['wear'] = @{ status = 'available'; value = ([string]$script:RenderWear + '%'); source = 'render' }
                Log-Line ('render: the disk wear was forced to ' + [string]$script:RenderWear + '% so the colour can be seen')
            }
            $wearLvl = 'ok'
            if ($wearNum -ge 80) { $wearLvl = 'bad' } elseif ($wearNum -ge 50) { $wearLvl = 'warn' }
            $null = $diskMetrics.Add((New-Metric -Value (([string]$c['wear'].value) -replace '[^0-9\.]', '') -Unit (T 'cd.pct') -Label (T 'cd.wear') -Pct $wearNum -Level $wearLvl))
            if ($wearNum -ge 80) { $diskLevel = 'bad' }
            elseif ($wearNum -ge 50) { if ((Get-MetricLevelRank $diskLevel) -lt 2) { $diskLevel = 'warn' } }
        }
        if ([string]$d.health -and [string]$d.health -ne 'Healthy') { $diskLevel = 'bad' }

        # Every number with the read that produced it. A number no read
        # produced is not shown at all, and is counted here.
        $unknownCount = 0
        $unknownValues = New-Object System.Collections.ArrayList
        foreach ($pair in @(@('powerOn', 'cd.powerOn'), @('readErrors', 'cd.readErr'), @('readErrorsUnc', 'cd.readErrUnc'), @('writeErrors', 'cd.writeErr'), @('writeErrorsUnc', 'cd.writeErrUnc'))) {
            $v = $null
            if ($null -ne $c) { $v = $c[$pair[0]] }
            if ($null -eq $v -or [string]$v.status -ne 'available') { $unknownCount = $unknownCount + 1; $null = $unknownValues.Add((T $pair[1])); continue }
            $src = ''
            try { $src = [string]$v.source } catch { $src = '' }
            $line = ''
            if ($src) { $line = ((T 'cd.via') -f ((T $pair[1]) + ': ' + [string]$v.value), $src) }
            else { $line = (T $pair[1]) + ': ' + [string]$v.value }
            $null = $diskDetails.Add((Format-BidiRun $line))
        }

        # the pane, in groups: what the drive said, what Windows said, and the
        # values neither of them reported, collected in one line at the end
        $groups = New-Object System.Collections.ArrayList
        $technical = New-Object System.Collections.ArrayList
        $gDrive = New-Object System.Collections.ArrayList
        $gWin = New-Object System.Collections.ArrayList
        foreach ($pair in @(@('powerOn', 'cd.powerOn'), @('readErrors', 'cd.readErr'), @('readErrorsUnc', 'cd.readErrUnc'), @('writeErrors', 'cd.writeErr'), @('writeErrorsUnc', 'cd.writeErrUnc'))) {
            $v = $null
            if ($null -ne $c) { $v = $c[$pair[0]] }
            if ($null -eq $v -or [string]$v.status -ne 'available') { continue }
            $val = [string]$v.value
            if ($pair[0] -eq 'powerOn') {
                $hrs = 0.0
                try { $hrs = [double]$val } catch { $hrs = 0 }
                if ($hrs -ge 8766) {
                    $yrs = 0.0
                    try { $yrs = [math]::Round($hrs / 8766.0, 1) } catch { $yrs = 0 }
                    $val = (T-Fmt 'cd.hoursUse' @($val, [string]$yrs))
                } elseif ($hrs -ge 720) {
                    $mos = 1
                    try { $mos = [int][math]::Round($hrs / 720.0, 0) } catch { $mos = 1 }
                    if ($mos -lt 1) { $mos = 1 }
                    $val = (T-Fmt 'cd.hoursMonths' @($val, [string]$mos))
                } elseif ($hrs -gt 0) {
                    $val = (T-Fmt 'cd.hoursOne' @($val))
                }
            }
            $row = @{ label = (T $pair[1]); value = $val }
            $src = ''
            try { $src = [string]$v.source } catch { $src = '' }
            if ($src -and $src -eq (T 'cd.srcCounters')) { $null = $gWin.Add($row) } else { $null = $gDrive.Add($row) }
        }
        foreach ($x in @($d.extras)) {
            if ($null -eq $x) { continue }
            $null = $gDrive.Add(@{ label = [string]$x.label; value = [string]$x.value })
        }
        if ($null -ne $c -and $null -ne $c['temp'] -and [string]$c['temp'].status -eq 'available') {
            $null = $gWin.Add(@{ label = (T 'cd.temp'); value = ([string]$c['temp'].value + ' ' + (T 'cd.celsius')) })
        }
        if ($null -ne $c -and $null -ne $c['wear'] -and [string]$c['wear'].status -eq 'available') {
            $null = $gWin.Add(@{ label = (T 'cd.wear'); value = [string]$c['wear'].value })
        }
        if ([string]$d.health) {
            $null = $gWin.Add(@{ label = (T 'cd.health'); value = (Get-HealthWord ([string]$d.health)) })
        }
        $diskGroups = $groups
        $diskTechnical = $technical
        $diskDetails = New-Object System.Collections.ArrayList
        if ($gDrive.Count -gt 0) { $null = $groups.Add(@{ title = (T 'grp.drive'); rows = @($gDrive) }) }
        if ($gWin.Count -gt 0) { $null = $groups.Add(@{ title = (T 'grp.windows'); rows = @($gWin) }) }

        # the diagnostic record goes to the log and to the copy action, never on
        # the face of the pane
        foreach ($a in @($d.attempts)) { if ([string]$a) { $null = $technical.Add([string]$a) } }
        $probeText2 = ''
        try { $probeText2 = [string]$d.probe } catch { $probeText2 = '' }
        if ($probeText2) { $null = $technical.Add('without administrator rights: ' + $probeText2) }
        if ($technical.Count -gt 0) { try { Log-Line ('disk ' + [string]$d.model + ': ' + (@($technical) -join ' | ')) } catch { } }

        if ($unknownCount -gt 0) {
            # The drive's own log answering for one number does not mean it
            # answered for the others: each missing one is said on its own line,
            # and the "did not answer" sentence is kept for a drive that gave
            # nothing at all.
            $driveRead = $false
            try { if ([string]$d.smartPath -eq 'NVMe' -or [string]$d.smartPath -eq 'ATA') { $driveRead = $true } } catch { $driveRead = $false }
            $powerOnKnown = $false
            try { if ($null -ne $c['powerOn'] -and [string]$c['powerOn'].status -eq 'available') { $powerOnKnown = $true } } catch { $powerOnKnown = $false }
            if ([bool]$d.needAdmin) {
                $null = $diskLines.Add((T 'cd.needAdmin'))
            } elseif (-not $driveRead -and -not $powerOnKnown) {
                $null = $diskLines.Add((T 'cd.noSmart'))
            }
            # collected in one line at the end instead of repeated between the
            # real numbers
            $names = (@($unknownValues) -join ' · ')
            if ($unknownValues.Count -eq 1) { $null = $diskLines.Add((T-Fmt 'grp.unknown1' @($names))) }
            else { $null = $diskLines.Add((T-Fmt 'grp.unknown' @([string]$unknownValues.Count, $names))) }
        }


        foreach ($d2 in $disks) {
            if ($d2 -eq $d) { continue }
            $null = $diskLines.Add([string]$d2.model + '  ' + [string]$d2.sizeGb + ' ' + (T 'cd.gb') + '  ' + (Get-HealthWord ([string]$d2.health)))
        }
    }

    # ---------------- battery
    $battLevel = 'none'
    $battMetrics = New-Object System.Collections.ArrayList
    $battLines = New-Object System.Collections.ArrayList
    $battDetails = New-Object System.Collections.ArrayList
    $b = $null
    try { $b = $H.battery } catch { $b = $null }
    if ($null -ne $b -and [bool]$b.present) {
        $bv = $null
        try { $bv = ConvertTo-HealthMap $b.values } catch { $bv = $null }
        $hp = -1
        try { $hp = [int]$b.healthPct } catch { $hp = -1 }
        if ($hp -ge 0) {
            $null = $battMetrics.Add((New-Metric -Value ([string]$hp) -Unit (T 'cd.pct') -Label (T 'cd.battHealth') -Pct $hp))
            $rtText = ''
            try { $rtText = [string]$H.battery.runTime } catch { $rtText = '' }
            if ($rtText) {
                $null = $battMetrics.Add((New-Metric -Value $rtText -Unit (T 'cd.min') -Label (T 'cd.timeLeft')))
            } else {
                $null = $battLines.Add((T 'cd.noTime'))
            }
            if ($hp -ge 80) { $battLevel = 'ok'; $null = $battLines.Add((T 'cd.battGood')) }
            elseif ($hp -ge 60) { $battLevel = 'warn'; $null = $battLines.Add((T 'cd.battWatch')) }
            else { $battLevel = 'bad'; $null = $battLines.Add((T 'cd.battBad')) }
        } else {
            $battLevel = 'none'
        }
        $designNum = 0
        $fullNum = 0
        try { $designNum = [int64]$b.design } catch { $designNum = 0 }
        try { $fullNum = [int64]$b.full } catch { $fullNum = 0 }
        if ($designNum -gt 0) {
            $null = $battMetrics.Add((New-Metric -Value ([string]$designNum) -Unit (T 'cd.mwh') -Label (T 'cd.design')))
        }
        if ($fullNum -gt 0) {
            $null = $battMetrics.Add((New-Metric -Value ([string]$fullNum) -Unit (T 'cd.mwh') -Label (T 'cd.full')))
        }
        if ($null -ne $bv -and [string]$bv['cycles'].status -eq 'available') {
            $null = $battMetrics.Add((New-Metric -Value ([string]$bv['cycles'].value) -Unit '' -Label (T 'cd.cycles')))
        }
        if ($null -ne $bv -and [string]$bv['charge'].status -eq 'available') {
            $chargeNum = 0.0
            try { $chargeNum = [double](([string]$bv['charge'].value) -replace '[^0-9\.]', '') } catch { $chargeNum = 0 }
            $null = $battMetrics.Add((New-Metric -Value ([string]$chargeNum) -Unit (T 'cd.pct') -Label (T 'cd.charge') -Pct $chargeNum))
        }
        $battDetails = New-Object System.Collections.ArrayList
        $battGroups = New-Object System.Collections.ArrayList
        $bRows = New-Object System.Collections.ArrayList
        if ($designNum -gt 0) { $null = $bRows.Add(@{ label = (T 'cd.design'); value = ([string]$designNum + ' ' + (T 'cd.mwh')) }) }
        if ($fullNum -gt 0) { $null = $bRows.Add(@{ label = (T 'cd.full'); value = ([string]$fullNum + ' ' + (T 'cd.mwh')) }) }
        if ($hp -ge 0) { $null = $bRows.Add(@{ label = (T 'cd.battHealth'); value = ([string]$hp + (T 'cd.pct')) }) }
        if ($null -ne $bv -and [string]$bv['cycles'].status -eq 'available') { $null = $bRows.Add(@{ label = (T 'cd.cycles'); value = [string]$bv['cycles'].value }) }
        if ($null -ne $bv -and [string]$bv['charge'].status -eq 'available') { $null = $bRows.Add(@{ label = (T 'cd.charge'); value = [string]$bv['charge'].value }) }
        if ($bRows.Count -gt 0) { $null = $battGroups.Add(@{ title = (T 'grp.battery'); rows = @($bRows) }) }
        $battTechnical = @('powercfg /batteryreport /XML')
    } else {
        $null = $battLines.Add((T 'cd.noBattery'))
    }

    # ---------------- memory
    $memLevel = 'none'
    $memMetrics = New-Object System.Collections.ArrayList
    $memLines = New-Object System.Collections.ArrayList
    $memDetails = New-Object System.Collections.ArrayList
    $mm = $null
    try { $mm = $H.memory } catch { $mm = $null }
    if ($null -ne $mm -and $mm.modules.Count -gt 0) {
        $memLevel = 'ok'
        $null = $memMetrics.Add((New-Metric -Value ([string]$mm.totalGb) -Unit (T 'cd.gb') -Label (T 'cd.total')))
        $null = $memMetrics.Add((New-Metric -Value ([string]$mm.modules.Count) -Unit '' -Label (T 'cd.modules')))
        $spd = ''
        try { $spd = [string]$mm.modules[0].speed } catch { $spd = '' }
        if ($spd) { $null = $memMetrics.Add((New-Metric -Value $spd -Unit 'MHz' -Label (T 'cd.speed'))) }
        $memGroups = New-Object System.Collections.ArrayList
        $mRows = New-Object System.Collections.ArrayList
        foreach ($mod in $mm.modules) {
            # the slot is the label, the module itself is the value: latin runs
            # stay together and the part number is not on the face of the card
            $val = [string]$mod.sizeGb + ' GB, ' + [string]$mod.speed + ' MHz'
            if ([string]$mod.maker) { $val = $val + ', ' + [string]$mod.maker }
            $null = $mRows.Add(@{ label = [string]$mod.slot; value = $val })
        }
        if ($mRows.Count -gt 0) { $null = $memGroups.Add(@{ title = (T 'grp.modules'); rows = @($mRows) }) }
        $memTechnical = @()
        foreach ($mod in $mm.modules) { $memTechnical += ([string]$mod.slot + ' ' + [string]$mod.maker + ' ' + [string]$mod.part) }
        $null = $memLines.Add((T 'cd.memNote'))
        $memDetails = New-Object System.Collections.ArrayList
    }

    # ---------------- freezes
    $frzLevel = 'none'
    $frzMetrics = New-Object System.Collections.ArrayList
    $frzLines = New-Object System.Collections.ArrayList
    $frzDetails = New-Object System.Collections.ArrayList
    $frzGroups = New-Object System.Collections.ArrayList
    $frzRows = New-Object System.Collections.ArrayList
    $fr = $F
    if ($null -eq $fr) { try { $fr = $H.freezes } catch { $fr = $null } }
    if ($null -ne $fr) {
        $days = 14
        try { $days = [int]$fr.days } catch { $days = 14 }
        $eps = $null
        try { $eps = $fr.episodes } catch { $eps = $null }
        $n = 0
        if ($null -ne $eps) { $n = @($eps).Count }
        $frzLevel = 'ok'
        if ($n -eq 0) {
            $null = $frzLines.Add((T-Fmt 'cd.frzNone' @([string]$days)))
        } else {
            $null = $frzMetrics.Add((New-Metric -Value ([string]$n) -Unit '' -Label (T 'cd.records')))
            $last = $null
            $offCount = 0
            foreach ($ep in @($eps)) {
                $when = ''
                try { $when = ([datetime]$ep.time).ToString('yyyy-MM-dd HH:mm') } catch { $when = '' }
                $causeLine = Get-FreezeCauseText $ep
                if ([string]$ep.cause -eq 'bugcheck') {
                    $bm = ''
                    try { $bm = Get-BugCheckMeaning ([int64]$ep.bugcheck) } catch { $bm = '' }
                    if ($bm) { $causeLine = $causeLine + ' ' + $bm }
                }
                # every episode has the same shape: when, what happened, and then
                # only the facts that exist for this one
                $null = $frzRows.Add(@{ label = $when; value = $causeLine })
                # the event list is Latin and numbers: its own row, read left to right
                if ([string]$ep.what) { $null = $frzRows.Add(@{ label = (T 'frz.rowWhat'); value = (Format-BidiWhole ([string]$ep.what)) }) }
                if ([string]$ep.cause -eq 'unexpected' -or [string]$ep.cause -eq 'power') {
                    $epPw = $null
                    try { $epPw = Get-PowerAtStop -Usage $H.battery.usage -Time $ep.time } catch { $epPw = $null }
                    if ($null -ne $epPw -and [bool]$epPw.known) {
                        $epPct = -1
                        try {
                            if ([int64]$epPw.charge -gt 0 -and [int64]$H.battery.full -gt 0) {
                                $epPct = [int][math]::Round(100.0 * [double]$epPw.charge / [double]$H.battery.full, 0)
                            }
                        } catch { $epPct = -1 }
                        if (-not [bool]$epPw.ac -and $epPct -ge 0) {
                            $null = $frzRows.Add(@{ label = (T 'frz.rowPower'); value = (Format-BidiWhole (T-Fmt 'frz.offBatteryDetail' @($when, [string]$epPct))) })
                        } elseif ([bool]$epPw.ac) {
                            $null = $frzRows.Add(@{ label = (T 'frz.rowPower'); value = (Format-BidiWhole (T-Fmt 'frz.offAcDetail' @($when))) })
                        }
                    }
                }
                if ($null -eq $last) { $last = $ep }
                # the case a person feels: the PC went off with nothing written down
                if ([string]$ep.cause -eq 'unexpected' -or [string]$ep.cause -eq 'power') { $offCount = $offCount + 1 }
                # a real disk, hardware or crash record is the serious one
                if ([string]$ep.cause -eq 'bugcheck' -or [string]$ep.cause -eq 'whea' -or [string]$ep.cause -eq 'disk') { $frzLevel = 'bad' }
                elseif ($frzLevel -ne 'bad') { $frzLevel = 'warn' }
            }
            if ($offCount -eq 1) { $null = $frzLines.Add((T 'frz.unexpected1')) }
            elseif ($offCount -eq 2) { $null = $frzLines.Add((T 'frz.unexpected2')) }
            elseif ($offCount -gt 2) { $null = $frzLines.Add((T-Fmt 'frz.unexpectedLine' @([string]$offCount))) }

            # what the power was when it went off, when the battery report knows
            $lastOff = $null
            foreach ($ep in @($eps)) {
                if ([string]$ep.cause -eq 'unexpected' -or [string]$ep.cause -eq 'power') {
                    if ($null -eq $lastOff -or [datetime]$ep.time -gt [datetime]$lastOff.time) { $lastOff = $ep }
                }
            }
            if ($null -ne $lastOff) {
                $pw = $null
                try { $pw = Get-PowerAtStop -Usage $H.battery.usage -Time $lastOff.time } catch { $pw = $null }
                if ($null -ne $pw -and [bool]$pw.known) {
                    $pct = -1
                    try {
                        if ([int64]$pw.charge -gt 0 -and [int64]$H.battery.full -gt 0) {
                            $pct = [int][math]::Round(100.0 * [double]$pw.charge / [double]$H.battery.full, 0)
                        }
                    } catch { $pct = -1 }
                    if (-not [bool]$pw.ac -and $pct -ge 0) { $null = $frzLines.Add((T-Fmt 'frz.offBattery' @([string]$pct))) }
                    elseif ([bool]$pw.ac) { $null = $frzLines.Add((T 'frz.offAc')) }
                }
            }
            if ($n -gt 0) {
                # Arabic keeps a numeric date; English spells the month, so neither guesses
                $lastFmt = 'dd MMM'
                if (Test-ArabicMode) { $lastFmt = 'dd/MM' }
                try { $null = $frzMetrics.Add((New-Metric -Value (([datetime]$eps[$n - 1].time).ToString($lastFmt)) -Unit '' -Label (T 'cd.lastStop'))) } catch { }
            }
        }
        if ($frzRows.Count -gt 0) {
            $null = $frzGroups.Add(@{ title = (T 'frz.groupEpisodes'); rows = @($frzRows) })
        }
        $null = $frzDetails.Add((T 'cd.detailsSource') -f (T 'cd.srcLog'))
    }

    # ---------------- system errors
    $errLevel = 'none'
    $errMetrics = New-Object System.Collections.ArrayList
    $errLines = New-Object System.Collections.ArrayList
    $errDetails = New-Object System.Collections.ArrayList
    $e = $null
    try { $e = $H.errors } catch { $e = $null }
    if ($null -ne $e) {
        $errLevel = 'ok'
        $crit = 0
        $errCount = 0
        try { $crit = [int]$e.critical } catch { $crit = 0 }
        try { $errCount = [int]$e.error } catch { $errCount = 0 }
        $null = $errMetrics.Add((New-Metric -Value ([string]$crit) -Unit '' -Label (T 'cd.critical')))
        $null = $errMetrics.Add((New-Metric -Value ([string]$errCount) -Unit '' -Label (T 'cd.errorsCount')))
        $null = $errMetrics.Add((New-Metric -Value ([string]$e.days) -Unit '' -Label (T 'cd.days')))
        $groups = $null
        try { $groups = $e.groups } catch { $groups = $null }
        $errTechnical = New-Object System.Collections.ArrayList
        if ($null -ne $groups -and @($groups).Count -gt 0) {
            $top = @($groups)[0]
            $null = $errLines.Add((T-Fmt 'cd.errTop' @(Get-ErrorPlain -Source ([string]$top.source) -Id ([int]$top.id))))
            # a service that failed to start or a DCOM timeout is noise until it is not:
            # it gets "worth a look", never red, unless it is a storage or hardware record
            foreach ($g in @($groups)) {
                $gid = 0
                try { $gid = [int]$g.id } catch { $gid = 0 }
                $when = ''
                try { $when = ([datetime]$g.last).ToString('yyyy-MM-dd HH:mm') } catch { $when = '' }
                # the face says what happened in plain words; the provider and
                # the id are the diagnostic record, not the message
                $plain = Get-ErrorPlain -Source ([string]$g.source) -Id $gid
                $errTechnical += ([string]$g.source + ' ' + [string]$g.id + ' x' + [string]$g.count)
                $null = $errDetails.Add($plain + ': ' + (T-Fmt 'cd.errCountLine' @([string]$g.count, $when)))
                # the same rule the freeze card uses: a number alone never decides.
                # a shutdown recorded here is already on the freezes card, so it
                # must not turn this one red as well.
                $kind = ''
                try { $kind = Test-FreezeMatch -Provider ([string]$g.source) -Id $gid } catch { $kind = '' }
                if ($kind -eq 'disk' -or $kind -eq 'whea' -or $kind -eq 'bugcheck') { $errLevel = 'bad' }
                elseif ($errLevel -ne 'bad') { $errLevel = 'warn' }
            }
        } else {
            $null = $errLines.Add((T-Fmt 'cd.errNone' @([string]$e.days)))
        }
    }

    # ---------------- maintenance
    $mntLevel = 'none'
    $mntMetrics = New-Object System.Collections.ArrayList
    $mntLines = New-Object System.Collections.ArrayList
    $mntDetails = New-Object System.Collections.ArrayList
    if ($null -ne $M) {
        $mr = $null
        try { $mr = $M['repair'] } catch { $mr = $null }
        if ($null -ne $mr) {
            $mntLevel = 'ok'
            foreach ($st in @($mr.steps)) {
                $res = (T 'mnt.stepOk')
                if (-not [bool]$st.ok) { $res = (T 'mnt.stepFailed'); $mntLevel = 'warn' }
                $lbl = [string]$st.id
                if ($lbl -eq 'dism') { $lbl = (T 'mnt.dism') }
                if ($lbl -eq 'sfc') { $lbl = (T 'mnt.sfc') }
                if ($lbl -eq 'chkdsk') { $lbl = (T 'mnt.disk') }
                $null = $mntDetails.Add($lbl + ': ' + $res + ', ' + (Get-ExitMeaning -Step ([string]$st.id) -Code ([int]$st.code)))
            }
        }
    }
    if ($null -eq $M -or $mntMetrics.Count -eq 0) {
        if ($null -eq $M) { $null = $mntLines.Add((T 'cd.maintNever')) }
    }

    # ---------------- this PC: uptime and the two security basics
    $pcLevel = 'none'
    $pcMetrics = New-Object System.Collections.ArrayList
    $pcLines = New-Object System.Collections.ArrayList
    $pcDetails = New-Object System.Collections.ArrayList
    $pcAction = $null
    $pcActions = @()
    $pc = $null
    try { $pc = $H.system } catch { $pc = $null }
    if ($null -ne $pc) {
        $pcLevel = 'ok'
        $upHours = -1
        try { $upHours = [int]$pc.uptimeHours } catch { $upHours = -1 }
        if ($upHours -ge 0) {
            if ($upHours -ge 48) {
                $days = [int][math]::Round($upHours / 24.0, 0)
                $null = $pcMetrics.Add((New-Metric -Value ([string]$days) -Unit (T 'cd.days') -Label (T 'cd.uptime')))
                $null = $pcLines.Add((T-Fmt 'cd.uptimeLine' @((T-Fmt 'cd.uptimeDays' @([string]$days)))))
            } else {
                $null = $pcMetrics.Add((New-Metric -Value ([string]$upHours) -Unit (T 'cd.hours') -Label (T 'cd.uptime')))
                $null = $pcLines.Add((T-Fmt 'cd.uptimeLine' @((T-Fmt 'cd.uptimeHours' @([string]$upHours)))))
            }
        }
        $fast = $null
        try { $fast = $pc.fastStartup } catch { $fast = $null }
        if ($fast -eq $true) { $null = $pcLines.Add((T 'cd.fastStartup')) }

        $def = $null
        try { $def = $pc.defender } catch { $def = $null }
        $bl = $null
        try { $bl = $pc.bitlocker } catch { $bl = $null }
        $defWord = (T 'st.unavailable')
        if ($def -eq $true) { $defWord = (T 'cd.defenderOn') }
        if ($def -eq $false) { $defWord = (T 'cd.defenderOff') }
        $blWord = (T 'cd.bitlockerUnknown')
        if ($bl -eq $true) { $blWord = (T 'cd.bitlockerOn') }
        if ($bl -eq $false) { $blWord = (T 'cd.bitlockerOff') }
        if ($null -ne $def -or $null -ne $bl) {
            $null = $pcMetrics.Add((New-Metric -Value $defWord -Unit '' -Label (T 'cd.defender')))
            if ($null -ne $bl) { $null = $pcMetrics.Add((New-Metric -Value $blWord -Unit '' -Label (T 'cd.bitlocker'))) }
        }
        # what starts with the machine: a count and a way to look, never a switch
        $startApps = $null
        try { $startApps = Get-StartupApps } catch { $startApps = $null }
        if ($null -ne $startApps -and [bool]$startApps.ok) {
            $startCount = [int]$startApps.count
            $null = $pcMetrics.Add((New-Metric -Value ([string]$startCount) -Unit '' -Label (T 'start.count')))
            if ($startCount -gt 0) {
                $lineKey = 'start.line'
                if ($startCount -eq 1) { $lineKey = 'start.line1' }
                $null = $pcLines.Add((T-Fmt $lineKey @([string]$startCount)))
            } else { $null = $pcLines.Add((T 'start.none')) }
            # names, publisher and whether it starts with the PC. No opinion
            # about which ones are safe to turn off: that is his call, not ours.
            $shown = 0
            foreach ($sa in @($startApps.items)) {
                if ($shown -ge 5) { break }
                $shown = $shown + 1
                $pubText = [string]$sa.publisher
                if (-not $pubText) { $pubText = (T 'start.noPub') }
                $state = (T 'start.off')
                if ([bool]$sa.enabled) { $state = (T 'start.on') }
                $null = $pcLines.Add((T-Fmt 'start.item' @([string]$sa.name, $pubText, $state)))
            }
            if ($startCount -gt $shown) { $null = $pcLines.Add((T-Fmt 'start.more' @([string]$startCount - $shown))) }
            $pcActions = @()
            $pcActions += @{ key = 'taskmgr'; label = (T 'act.taskmgr'); why = (T 'act.taskmgrWhy') }
        } else {
            $null = $pcLines.Add((T 'start.unknown'))
        }

        if ($null -ne $checkDiff) {
            try { if ([string]$checkDiff.security) { $null = $pcLines.Add([string]$checkDiff.security) } } catch { }
        }

        if ($def -eq $false) {
            $null = $pcLines.Add((T 'cd.secWarn'))
            $pcLevel = 'warn'
        } elseif ($bl -eq $false) {
            $null = $pcLines.Add((T 'cd.secNoBL'))
            $pcAction = @{ key = 'bitlocker'; label = (T 'act.bitlocker'); why = (T 'act.bitlockerWhy') }
        } elseif ($def -eq $true) {
            $null = $pcLines.Add((T 'cd.secOk'))
        }
        # which build this is, so a screenshot answers the question
        $null = $pcMetrics.Add((New-Metric -Value ([string]$ScriptVersion) -Unit '' -Label (T 'cd.version')))

        # a way to ask GitHub now, instead of waiting for the next automatic
        # check. It is a question, not a change: nothing is downloaded here.
        $pcActions += @{ key = 'checkupdate'; label = (T 'act.checkupdate'); why = (T 'act.checkupdateWhy') }

        # and what the last check found, so the card answers without a press
        $upInfo = $null
        try { $upInfo = $S['UpdateInfo'] } catch { $upInfo = $null }
        if ($null -ne $upInfo -and [string]$upInfo['latest']) {
            $when = Get-CheckedAtText ([string]$upInfo['checkedAt'])
            if ($when) { $null = $pcLines.Add((T-Fmt 'cd.lastCheck' @([string]$upInfo['latest'], $when))) }
            else { $null = $pcLines.Add((T-Fmt 'cd.lastCheckNoTime' @([string]$upInfo['latest']))) }
        }
        if ($null -ne $pc.bootTime) {
            $when = ''
            try { $when = ([datetime]$pc.bootTime).ToString('yyyy-MM-dd HH:mm') } catch { $when = '' }
            if ($when) { $null = $pcDetails.Add((T 'cd.uptime') + ': ' + $when) }
        }
    }

    # ---------------- the cards, in order
    if ($null -ne $checkDiff) {
        try {
            if ([string]$checkDiff.free) { $null = $diskLines.Add([string]$checkDiff.free) }
            if ([string]$checkDiff.media) { $null = $diskLines.Add([string]$checkDiff.media) }
        } catch { }
    }
    $null = $cards.Add((New-HealthCard -Key 'disks' -Icon 'disk' -Title (T 'cd.disks') -Level $diskLevel -Chip (Get-HealthChip $diskLevel) -Metrics $diskMetrics -Lines $diskLines -Details $diskDetails -Source 'storage counters + DeviceIoControl' -Groups $diskGroups -Technical $diskTechnical -Action $diskAction))
    if ($null -ne $checkDiff) {
        try { if ([string]$checkDiff.battery) { $null = $battLines.Add([string]$checkDiff.battery) } } catch { }
    }
    $null = $cards.Add((New-HealthCard -Key 'battery' -Icon 'battery' -Title (T 'cd.battery') -Level $battLevel -Chip (Get-HealthChip $battLevel) -Metrics $battMetrics -Lines $battLines -Details $battDetails -Source 'powercfg' -Groups $battGroups -Technical $battTechnical))
    $null = $cards.Add((New-HealthCard -Key 'memory' -Icon 'memory' -Title (T 'cd.memory') -Level $memLevel -Chip (Get-HealthChip $memLevel) -Metrics $memMetrics -Lines $memLines -Details $memDetails -Source 'Win32_PhysicalMemory' -Groups $memGroups -Technical $memTechnical))
    $null = $cards.Add((New-HealthCard -Key 'pc' -Icon 'gear' -Title (T 'cd.pc') -Level $pcLevel -Chip (Get-HealthChip $pcLevel) -Metrics $pcMetrics -Lines $pcLines -Details $pcDetails -Source 'Win32_OperatingSystem' -Action $pcAction -Actions $pcActions))
    if ($null -ne $checkDiff) {
        try { if ([string]$checkDiff.crashes) { $null = $frzLines.Add([string]$checkDiff.crashes) } } catch { }
    }
    $null = $cards.Add((New-HealthCard -Key 'freezes' -Icon 'freeze' -Title (T 'cd.freezes') -Level $frzLevel -Chip (Get-HealthChip $frzLevel) -Metrics $frzMetrics -Lines $frzLines -Details $frzDetails -Source 'System log' -Groups $frzGroups))
    $null = $cards.Add((New-HealthCard -Key 'errors' -Icon 'error' -Title (T 'cd.errors') -Level $errLevel -Chip (Get-HealthChip $errLevel) -Metrics $errMetrics -Lines $errLines -Details $errDetails -Source 'System log' -Technical $errTechnical))
    $mntAction = $null
    if ([string]$mntLevel -eq 'none') { $mntAction = @{ key = 'maintenance'; label = (T 'act.maint'); why = (T 'act.maintWhy') } }
    $null = $cards.Add((New-HealthCard -Key 'maint' -Icon 'gear' -Title (T 'cd.maint') -Level $mntLevel -Chip (Get-HealthChip $mntLevel) -Metrics $mntMetrics -Lines $mntLines -Details $mntDetails -Source '' -Action $mntAction))

    # ---------------- the one line at the top
    $counted = 0
    foreach ($card in $cards) { if ([string]$card.level -eq 'warn' -or [string]$card.level -eq 'bad') { $counted = $counted + 1 } }
    $overall = Get-WorstLevel @($cards | ForEach-Object { $_.level })
    $title = ''
    $sub = ''
    if ($overall -eq 'bad') {
        $title = (T-Fmt 'vd.bad' @([string]$counted))
        if ($counted -eq 1) { $title = (T 'vd.bad1') }
        if ($counted -eq 2) { $title = (T 'vd.bad2') }
        $sub = (T-Fmt 'vd.sub.bad' @($stampText))
    } elseif ($overall -eq 'warn') {
        $title = (T-Fmt 'vd.warn' @([string]$counted))
        if ($counted -eq 1) { $title = (T 'vd.warn1') }
        if ($counted -eq 2) { $title = (T 'vd.warn2') }
        $sub = (T-Fmt 'vd.sub.warn' @($stampText))
    } else {
        $title = (T 'vd.ok')
        $sub = (T-Fmt 'vd.sub.ok' @($stampText))
    }

    return @{
        level = $overall
        title = $title
        subtitle = $sub
        stamp = $stampText
        cards = $cards
        elevated = $(try { [bool]$H.elevated } catch { $false })
    }
}

function Get-HealthChip {
    param([string]$Level)
    if ($Level -eq 'bad') { return (T 'vd.chip.bad') }
    if ($Level -eq 'warn') { return (T 'vd.chip.warn') }
    if ($Level -eq 'ok') { return (T 'vd.chip.ok') }
    return (T 'vd.chip.none')
}


function Get-HealthIconSvg {
    param([string]$Kind)
    $open = '<svg class="ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round">'
    if ($Kind -eq 'disk') {
        return $open + '<rect x="3" y="4" width="18" height="16" rx="3"/><circle cx="9" cy="12" r="2.2"/><line x1="14" y1="9" x2="18" y2="9"/><line x1="14" y1="12" x2="18" y2="12"/><line x1="14" y1="15" x2="18" y2="15"/></svg>'
    }
    if ($Kind -eq 'battery') {
        return $open + '<rect x="2" y="7" width="17" height="10" rx="2"/><rect x="20" y="10" width="2" height="4" rx="1"/><rect x="4.5" y="9.5" width="8" height="5" rx="1" fill="currentColor" stroke="none"/></svg>'
    }
    if ($Kind -eq 'memory') {
        return $open + '<rect x="5" y="8" width="14" height="8" rx="1.5"/><line x1="8" y1="16" x2="8" y2="19"/><line x1="12" y1="16" x2="12" y2="19"/><line x1="16" y1="16" x2="16" y2="19"/><line x1="9" y1="5" x2="9" y2="8"/><line x1="15" y1="5" x2="15" y2="8"/></svg>'
    }
    if ($Kind -eq 'freeze') {
        return $open + '<line x1="12" y1="3" x2="12" y2="21"/><line x1="4.5" y1="7.5" x2="19.5" y2="16.5"/><line x1="19.5" y1="7.5" x2="4.5" y2="16.5"/><circle cx="12" cy="12" r="2.4"/></svg>'
    }
    if ($Kind -eq 'error') {
        return $open + '<path d="M12 3.5 21.5 20H2.5z"/><line x1="12" y1="10" x2="12" y2="14.5"/><circle cx="12" cy="17.2" r="0.9" fill="currentColor" stroke="none"/></svg>'
    }
    return $open + '<circle cx="12" cy="12" r="3.2"/><line x1="12" y1="2.5" x2="12" y2="6"/><line x1="12" y1="18" x2="12" y2="21.5"/><line x1="2.5" y1="12" x2="6" y2="12"/><line x1="18" y1="12" x2="21.5" y2="12"/><line x1="5.2" y1="5.2" x2="7.7" y2="7.7"/><line x1="16.3" y1="16.3" x2="18.8" y2="18.8"/><line x1="18.8" y1="5.2" x2="16.3" y2="7.7"/><line x1="7.7" y1="16.3" x2="5.2" y2="18.8"/></svg>'
}

function Add-HealthCardsHtml {
    param($Lines, $Model)

    $lvl = [string]$Model.level
    $null = $Lines.Add('<div class="banner ' + $lvl + '">')
    $null = $Lines.Add('<div class="t">' + (Html-Text ([string]$Model.title)) + '</div>')
    $null = $Lines.Add('<div class="s">' + (Html-Text ([string]$Model.subtitle)) + '</div>')
    $null = $Lines.Add('</div>')

    $null = $Lines.Add('<div class="cards">')
    foreach ($card in @($Model.cards)) {
        $cl = [string]$card.level
        $chipClass = 'none'
        if ($cl -eq 'ok') { $chipClass = 'ok' }
        if ($cl -eq 'warn') { $chipClass = 'warn' }
        if ($cl -eq 'bad') { $chipClass = 'bad' }
        $null = $Lines.Add('<div class="card">')
        $null = $Lines.Add('<div class="h">' + (Get-HealthIconSvg ([string]$card.icon)) + '<div class="ti">' + (Html-Text ([string]$card.title)) + '</div><span class="chip ' + $chipClass + '">' + (Html-Text ([string]$card.chip)) + '</span></div>')

        $metrics = @($card.metrics)
        if ($metrics.Count -gt 0) {
            $null = $Lines.Add('<div class="metrics">')
            foreach ($mt in $metrics) {
                $null = $Lines.Add('<div class="metric">')
                $unit = ''
                if ([string]$mt.unit) {
                    $sep = ' '
                    if ([string]$mt.unit -eq '%' -or [string]$mt.unit -eq ([string](T 'cd.celsius'))) { $sep = '' }
                    $unit = $sep + '<span class="u">' + (Html-Text ([string]$mt.unit)) + '</span>'
                }
                $null = $Lines.Add('<div class="v">' + (Html-Text ([string]$mt.value)) + $unit + '</div>')
                $null = $Lines.Add('<div class="l">' + (Html-Text ([string]$mt.label)) + '</div>')
                if ([double]$mt.pct -ge 0) {
                    $pw = [double]$mt.pct
                    if ($pw -gt 100) { $pw = 100 }
                    if ($pw -lt 0) { $pw = 0 }
                    $mcls = 'meter'
                    if ([string]$mt.level -eq 'warn') { $mcls = 'meter warn' }
                    if ([string]$mt.level -eq 'bad') { $mcls = 'meter bad' }
                    $null = $Lines.Add('<div class="' + $mcls + '"><div class="f" style="width:' + [string][math]::Round($pw) + '%"></div></div>')
                }
                $null = $Lines.Add('</div>')
            }
            $null = $Lines.Add('</div>')
        }

        foreach ($ln in @($card.lines)) {
            if ([string]$ln) { $null = $Lines.Add('<div class="line">' + (Html-Text ([string]$ln)) + '</div>') }
        }

        # the action lives in the tool; here it is named, not offered as a button that cannot be pressed
        $cardActions = @()
        try { $cardActions = @($card['actions']) } catch { $cardActions = @() }
        if ($cardActions.Count -eq 0) {
            $one = $null
            try { $one = $card['action'] } catch { $one = $null }
            if ($null -ne $one) { $cardActions = @($one) }
        }
        foreach ($cardAction in $cardActions) {
            if ($null -eq $cardAction) { continue }
            if (-not [string]$cardAction['label']) { continue }
            $null = $Lines.Add('<div class="act">' + (Html-Text (T-Fmt 'act.inTool' @([string]$cardAction['label']))) + '</div>')
        }

        $details = @($card.details)
        $groups = $null
        try { $groups = $card['groups'] } catch { $groups = $null }
        $hasGroups = ($null -ne $groups -and @($groups).Count -gt 0)
        if ($hasGroups -or $details.Count -gt 0) {
            $null = $Lines.Add('<details open><summary>' + (Html-Text (T 'vd.details')) + '</summary><div class="d">')
            if ($hasGroups) {
                # one heading per source, one row per fact, the value on the right
                foreach ($g in @($groups)) {
                    if ($null -eq $g) { continue }
                    $title = ''
                    try { $title = [string]$g['title'] } catch { $title = '' }
                    if (-not $title) { continue }
                    $null = $Lines.Add('<div class="dgroup">' + (Html-Text $title) + '</div>')
                    foreach ($r in @($g['rows'])) {
                        if ($null -eq $r) { continue }
                        $null = $Lines.Add('<div class="drow"><span class="dl">' + (Html-Text ([string]$r['label'])) + '</span><span class="dv">' + (Html-Text ([string]$r['value'])) + '</span></div>')
                    }
                }
            } else {
                foreach ($dd in $details) {
                    $line = [string]$dd
                    if (-not $line) { continue }
                    $cls = 'dline'
                    if ([regex]::IsMatch($line, '[\u0600-\u06FF]')) { $cls = 'dline rtl' }
                    $null = $Lines.Add('<div class="' + $cls + '">' + (Html-Text $line) + '</div>')
                }
            }
            $null = $Lines.Add('</div></details>')
        }
        $null = $Lines.Add('</div>')
    }
    $null = $Lines.Add('</div>')
}

function Add-HtmlTable {
    param($Lines, $Headers, $Rows)

    $tbl = '<table>'
    if (Test-ArabicMode) { $tbl = '<table class="rt">' }
    $null = $Lines.Add($tbl)
    $head = '<thead><tr>'
    foreach ($x in $Headers) { $head = $head + '<th>' + (Format-TableCell $x) + '</th>' }
    $head = $head + '</tr></thead>'
    $null = $Lines.Add($head)
    $null = $Lines.Add('<tbody>')

    foreach ($r in $Rows) {
        $line = '<tr>'
        foreach ($c in $r) {
            $isRaw = $false
            if ($c -is [hashtable]) {
                if ($c.ContainsKey('Raw')) { $isRaw = $true }
            }
            if ($isRaw) {
                $line = $line + '<td>' + [string]$c['Raw'] + '</td>'
            } else {
                $line = $line + '<td>' + (Format-TableCell $c) + '</td>'
            }
        }
        $line = $line + '</tr>'
        $null = $Lines.Add($line)
    }

    $null = $Lines.Add('</tbody></table>')
}

function Get-ProblemFamilyAction {
    param([string]$Family)
    if ($Family -eq 'missing-driver') { return (T 'act.missing-driver') }
    if ($Family -eq 'failed-start') { return (T 'act.failed-start') }
    if ($Family -eq 'disabled') { return (T 'act.disabled') }
    if ($Family -eq 'reboot') { return (T 'act.reboot') }
    if ($Family -eq 'hardware') { return (T 'act.hardware') }
    if ($Family -eq 'resource') { return (T 'act.resource') }
    if ($Family -eq 'blocked') { return (T 'act.blocked') }
    return (T 'act.other')
}

function Get-StatusCell {
    param([string]$Status)
    if (-not $Status) { return @{ Raw = ('<span class="dim">' + (Html-Text (T 'rep.unknown')) + '</span>') } }
    if ($Status -eq 'OK') { return @{ Raw = '<span class="ok">' + (Html-Text (Get-StatusText 'OK')) + '</span>' } }
    return @{ Raw = ('<span class="bad">' + (Html-Text (Get-StatusText $Status)) + '</span>') }
}

function Write-Reports {
    param($State, [string]$OutDir, [string]$Stamp, [switch]$OpenReport)

    $sys = $State['Sys']
    if ($null -eq $sys) {
        $sys = Get-SystemFacts
        $State['Sys'] = $sys
    }
    $devices = $State['Devices']
    $updates = $State['Updates']
    $results = $State['InstallResults']
    $changes = $State['Changes']
    $wuInfo = $State['WuInfo']
    $mode = [string]$State['Mode']
    $bk = $State['Backup']

    if ($null -eq $devices) { $devices = @() }
    if ($null -eq $updates) { $updates = New-Object System.Collections.ArrayList }
    if ($null -eq $results) { $results = New-Object System.Collections.ArrayList }
    if ($null -eq $changes) { $changes = New-Object System.Collections.ArrayList }

    $links = Get-VendorGuidance -Sys $sys -Devices $devices
    $policy = Get-DriverPolicyFacts

    $problems = @($devices | Where-Object { $_.Status -and $_.Status -ne 'OK' })

    $html = New-Object System.Collections.ArrayList

    $css = 'body{font-family:"Segoe UI",Tahoma,Arial,sans-serif;margin:28px;color:#1b1b1b;background:#fff}' +
           'h1{font-size:22px;margin:0 0 2px}' +
           'h2{font-size:16px;margin:26px 0 8px;border-bottom:1px solid #e3e6ea;padding-bottom:5px}' +
           'table{border-collapse:collapse;width:100%;font-size:13px;margin:6px 0 14px;direction:ltr}' +
           'th,td{border:1px solid #e3e6ea;padding:5px 8px;text-align:left;vertical-align:top}' +
           'th{background:#f4f6f8;font-weight:600}' +
           'tr:nth-child(even) td{background:#fbfcfd}' +
           'a{color:#1a56db;text-decoration:none}a:hover{text-decoration:underline}' +
           '.ok{color:#0a7b34;font-weight:600}.bad{color:#b3261e;font-weight:600}.dim{color:#777}' +
           '.box{background:#f6f8fa;border:1px solid #e3e6ea;border-radius:6px;padding:12px 16px;margin:12px 0}' +
           '.meta{color:#555;font-size:13px;margin-bottom:6px}' +
           '.rtl{direction:rtl;text-align:right;font-size:14px;line-height:1.8}' +
           'table.rt{direction:rtl}' +
           'table.rt th,table.rt td{text-align:right}' +
           'table.rt th span.ltr,table.rt td span.ltr{direction:ltr;unicode-bidi:isolate;text-align:left;display:inline-block}' +
           'table.rt th span.rtl,table.rt td span.rtl{direction:rtl;unicode-bidi:isolate;text-align:right}' +
           '.banner{border-radius:10px;padding:18px 20px;margin:14px 0 18px;border:1px solid transparent}' +
           '.banner .t{font-size:22px;font-weight:700;line-height:1.2}' +
           '.banner .s{font-size:13px;margin-top:6px;opacity:.85}' +
           '.banner.ok{background:#e8f5ec;border-color:#bfe3cb;color:#0b5132}' +
           '.banner.warn{background:#fef6e0;border-color:#f0dca8;color:#6b4a00}' +
           '.banner.bad{background:#fdecea;border-color:#f3c4bf;color:#7a1d17}' +
           '.cards{display:grid;grid-template-columns:1fr;gap:12px}' +
           '.card{background:#fff;border:1px solid #e3e6ea;border-radius:10px;padding:14px 16px}' +
           '.card .h{display:flex;align-items:center;gap:10px;margin-bottom:10px}' +
           '.card .h .ic{width:26px;height:26px;flex:0 0 26px;color:#41506b}' +
           '.card .h .ti{font-size:15px;font-weight:600;flex:1}' +
           '.chip{font-size:12px;font-weight:600;padding:3px 10px;border-radius:999px;white-space:nowrap}' +
           '.chip.ok{background:#e6f4ea;color:#0f7b3e}.chip.warn{background:#fef3c7;color:#8a5a00}' +
           '.chip.bad{background:#fce8e6;color:#b3261e}.chip.none{background:#eef1f5;color:#44506b}' +
           '.metrics{display:flex;flex-wrap:wrap;gap:22px;margin:4px 0 6px}' +
           '.metric{min-width:104px}' +
           '.metric .v{font-size:24px;font-weight:700;line-height:1.1}' +
           '.metric .v .u{font-size:13px;font-weight:600;opacity:.65}' +
           '.metric .l{font-size:12px;color:#667085;margin-top:2px}' +
           '.meter{height:6px;border-radius:3px;background:#eef1f5;margin-top:8px;overflow:hidden;width:104px}' +
           '.meter .f{height:6px;border-radius:3px;background:#2563eb}' +
           '.meter.warn .f{background:#b7791f}.meter.bad .f{background:#b3261e}' +
           '.line{font-size:12.5px;color:#475467;margin-top:6px}' +
           'details{margin-top:8px}summary{cursor:pointer;font-size:12.5px;color:#1a56db;outline:none}' +
           'details .d{font-size:12px;color:#475467;margin-top:6px}' +'.dline{font-family:Consolas,monospace;direction:ltr;text-align:left;line-height:1.7}' +'.dline.rtl{font-family:"Segoe UI",Tahoma,Arial,sans-serif;font-size:12.5px;direction:rtl;text-align:right;line-height:1.9}' +'.dgroup{font-size:11.5px;font-weight:700;color:#344054;margin:10px 0 4px;letter-spacing:.2px}' +'.drow{display:flex;gap:12px;padding:3px 0;border-bottom:1px solid #F2F4F7;direction:inherit}' +'.dl{flex:0 0 46%;color:#667085}' +'.dv{flex:1;color:#101828;font-weight:600}' +'.dunk{font-size:11.5px;color:#667085;margin-top:8px;font-style:italic}' +'.act{font-size:12px;color:#1D4ED8;margin-top:8px;font-weight:600}' +
           '.small{color:#666;font-size:12px}pre{background:#f6f8fa;border:1px solid #e3e6ea;padding:10px;font-size:12px;overflow:auto}'

    $null = $html.Add('<!DOCTYPE html>')
    $htmlLang = 'en'
    if (Test-ArabicMode) { $htmlLang = 'ar' }
    $htmlDir = 'ltr'
    if (Test-ArabicMode) { $htmlDir = 'rtl' }
    $null = $html.Add('<html lang="' + $htmlLang + '" dir="' + $htmlDir + '"><head><meta charset="utf-8">')
    $null = $html.Add('<title>' + (Html-Text (T 'rep.title')) + ' - ' + (Html-Text $sys.Machine) + '</title>')
    $null = $html.Add('<style>' + $css + '</style></head><body>')

    $null = $html.Add('<h1>' + (Html-Text (T 'rep.title')) + '</h1>')
    $null = $html.Add('<div class="small">' + (Html-Text (T 'rep.privacy')) + '</div>')
    $modeWord = $mode
    if ($mode -eq 'Scan') { $modeWord = (T 'mode.scan') }
    if ($mode -eq 'Install') { $modeWord = (T 'mode.install') }
    if ($mode -eq 'Backup') { $modeWord = (T 'mode.backup') }
    $null = $html.Add('<div class="meta">' + (Html-Text $sys.Machine) + ' &middot; ' + (Html-Text $sys.UserName) + ' &middot; ' + (Html-Text $Stamp) + ' &middot; ' + (Html-Text (T 'rep.runMode')) + ': ' + (Html-Text $modeWord) + '</div>')

    # Summary box, in the language the tool is set to
    $sumClass = 'box'
    if (Test-ArabicMode) { $sumClass = 'box rtl' }
    $null = $html.Add('<div class="' + $sumClass + '">')
    $null = $html.Add('<b>' + (Html-Text (T 'rep.summaryTitle')) + '</b><br>')
    $null = $html.Add((T 'rep.summaryBody'))
    $null = $html.Add('</div>')

    # What this run did
    $null = $html.Add('<h2>' + (Html-Text (T 'rep.didTitle')) + '</h2>')
    $null = $html.Add('<div class="box">')
    if ($mode -eq 'Install') {
        $installedCount = 0
        foreach ($r in $results) { if ([int]$r['code'] -eq 2 -or [int]$r['code'] -eq 3) { $installedCount = $installedCount + 1 } }
        $null = $html.Add((T-Fmt 'rep.didInstall' @([string]$results.Count, [string]$installedCount)))
        if ($bk) {
            if ([bool]$bk.ok) { $null = $html.Add((T 'rep.didBackupOk')) }
            else { $null = $html.Add((T 'rep.didBackupBad')) }
        }
    } else {
        $null = $html.Add((T 'rep.didReadOnly'))
    }
    $null = $html.Add((T-Fmt 'rep.didCounts' @([string]$devices.Count, [string]$problems.Count, [string]$updates.Count)))
    $null = $html.Add('</div>')

    # Backup
    if ($bk) {
        $null = $html.Add('<h2>' + (Html-Text (T 'rep.backupTitle')) + '</h2>')
        $bkResult = (T 'rep.backupOk')
        if (-not [bool]$bk.ok) { $bkResult = (T 'rep.backupBad') }
        $bkRows = New-Object System.Collections.ArrayList
        $null = $bkRows.Add(@((T 'rep.folder'), [string]$bk.folder))
        $null = $bkRows.Add(@((T 'rep.packages'), [string]$bk.files))
        $null = $bkRows.Add(@((T 'rep.size'), (Get-SizeText $bk.size)))
        $null = $bkRows.Add(@((T 'rep.method'), [string]$bk.method))
        $null = $bkRows.Add(@((T 'rep.restorePoint'), [string]$bk.restorePoint))
        $null = $bkRows.Add(@((T 'rep.result'), $bkResult))
        Add-HtmlTable -Lines $html -Headers @((T 'rep.item'), (T 'rep.value')) -Rows $bkRows
        $null = $html.Add('<div class="box"><b>' + (Html-Text (T 'rep.restoreTitle')) + '</b><ol>')
        $null = $html.Add('<li>' + (T 'rep.restore1') + '</li>')
        $null = $html.Add('<li>' + (T 'rep.restore2') + '</li>')
        $null = $html.Add('<li>' + (T 'rep.restore3') + '</li>')
        $null = $html.Add('<li>' + (T 'rep.restore4') + '</li>')
        $null = $html.Add('</ol></div>')
    }

    # System
    $null = $html.Add('<h2>' + (Html-Text (T 'rep.sysTitle')) + '</h2>')
    $sysRows = New-Object System.Collections.ArrayList
    $null = $sysRows.Add(@((T 'rep.windows'), $sys.OS))
    $null = $sysRows.Add(@((T 'rep.make'), ($sys.Maker + ' ' + $sys.ModelExact).Trim()))
    if ($sys.Product) { $null = $sysRows.Add(@((T 'rep.modelWindows'), [string]$sys.Model)) }
    if ($sys.Serial) { $null = $sysRows.Add(@((T 'rep.serial'), [string]$sys.Serial)) }
    if ($sys.Board) { $null = $sysRows.Add(@((T 'rep.board'), [string]$sys.Board)) }
    $null = $sysRows.Add(@((T 'rep.cpu'), $sys.CPU))
    $null = $sysRows.Add(@((T 'rep.ram'), $sys.RAM))
    $null = $sysRows.Add(@((T 'rep.bios'), ($sys.BIOS + '  ' + $sys.BIOSDate).Trim()))
    $null = $sysRows.Add(@((T 'rep.gpu'), $sys.GPU))
    $null = $sysRows.Add(@((T 'rep.gpuDriver'), $sys.GPUDriver))
    Add-HtmlTable -Lines $html -Headers @((T 'rep.item'), (T 'rep.value')) -Rows $sysRows

    # Updates
    $null = $html.Add('<h2>' + (Html-Text (T 'rep.updTitle')) + '</h2>')
    if ($updates.Count -gt 0) {
        $upRows = New-Object System.Collections.ArrayList
        foreach ($u in $updates) {
            $devName = ''
            if ($u.DeviceName) { $devName = $u.DeviceName }
            $null = $upRows.Add(@(
                [string]$u.Index,
                [string]$u.Title,
                [string]$u.Version,
                [string]$u.SizeText,
                $devName,
                [string]$u.VersionDate
            ))
        }
        Add-HtmlTable -Lines $html -Headers @((T 'rep.colNo'), (T 'rep.colUpdate'), (T 'rep.colVersion'), (T 'rep.colSize'), (T 'rep.colDeviceOnPc'), (T 'rep.colDate')) -Rows $upRows
    } else {
        $null = $html.Add('<div class="box">' + (Html-Text (T 'rep.noUpdates')))
        if ($wuInfo) {
            if ($wuInfo['error']) { $null = $html.Add('<br>' + (Html-Text (T-Fmt 'rep.lastSearchMsg' @([string]$wuInfo['error'])))) }
        }
        $null = $html.Add('<br>' + (Html-Text (T 'rep.noUpdatesWhy')) + '</div>')
    }

    # Install results
    if ($results.Count -gt 0) {
        $null = $html.Add('<h2>' + (Html-Text (T 'rep.instTitle')) + '</h2>')
        $resRows = New-Object System.Collections.ArrayList
        foreach ($r in $results) {
            $note = [string]$r['note']
            $null = $resRows.Add(@(
                [string]$r['title'],
                [string]$r['download'],
                [string]$r['install'],
                [string]$r['hresult'],
                (([string]$r['reboot']) -replace 'True', (T 'rep.yes') -replace 'False', (T 'rep.no')),
                $note
            ))
        }
        Add-HtmlTable -Lines $html -Headers @((T 'rep.colUpdate'), (T 'rep.colDownload'), (T 'rep.colInstall'), (T 'rep.colError'), (T 'rep.colRestart'), (T 'rep.colNote')) -Rows $resRows
    }

    # Changes
    if ($changes.Count -gt 0) {
        $null = $html.Add('<h2>' + (Html-Text (T 'rep.chgTitle')) + '</h2>')
        $chRows = New-Object System.Collections.ArrayList
        foreach ($c in $changes) {
            $null = $chRows.Add(@(
                [string]$c.Name,
                [string]$c.Class,
                (([string]$c.OldVersion) + '  ' + [string]$c.OldDate).Trim(),
                (([string]$c.NewVersion) + '  ' + [string]$c.NewDate).Trim(),
                [string]$c.OldStatus,
                [string]$c.NewStatus
            ))
        }
        Add-HtmlTable -Lines $html -Headers @((T 'col.device'), (T 'col.class'), (T 'rep.colBefore'), (T 'rep.colAfter'), (T 'rep.colStatusBefore'), (T 'rep.colStatusAfter')) -Rows $chRows
        $null = $html.Add('<div class="small">' + (Html-Text (T 'rep.chgNote')) + '</div>')
    }

    # Problems
    if ($problems.Count -gt 0) {
        $null = $html.Add('<h2>' + (Html-Text (T 'rep.probTitle')) + '</h2>')
        $pRows = New-Object System.Collections.ArrayList
        foreach ($p in $problems) {
            $pCode = -1
            try { $pCode = [int]$p.Problem } catch { $pCode = -1 }
            $pName = Get-ProblemName $pCode
            $pDisabled = ([string]$p.Status -eq 'Disabled')
            $pFamily = Get-ProblemFamily -Name $pName -Code $pCode -HasDriver ([bool]$p.Version) -Disabled $pDisabled -Status ([string]$p.Status)
            $codeCell = [string]$p.Problem
            if ($pName) { $codeCell = $pName + ' (' + [string]$pCode + ')' }
            $null = $pRows.Add(@(
                [string]$p.Name,
                [string]$p.Class,
                (Get-StatusCell $p.Status),
                $codeCell,
                $pFamily,
                (Get-ProblemFamilyAction $pFamily),
                [string]$p.Version,
                [string]$p.Provider
            ))
        }
        Add-HtmlTable -Lines $html -Headers @((T 'col.device'), (T 'col.class'), (T 'col.status'), (T 'rep.colProblemCode'), (T 'rep.colKind'), (T 'rep.colCanDo'), (T 'col.drvVersion'), (T 'col.provider')) -Rows $pRows
        $null = $html.Add('<div class="small">' + (Html-Text (T 'rep.probNote')) + '</div>')
    }

    # Fix attempts
    $fixes = $State['FixAttempts']
    if ($null -ne $fixes -and $fixes.Count -gt 0) {
        $null = $html.Add('<h2>' + (Html-Text (T 'rep.fixTitle')) + '</h2>')
        $fRows = New-Object System.Collections.ArrayList
        foreach ($fx in $fixes) {
            $null = $fRows.Add(@(
                [string]$fx['device'],
                [string]$fx['class'],
                [string]$fx['before'],
                [string]$fx['action'],
                [string]$fx['result'],
                [string]$fx['after']
            ))
        }
        Add-HtmlTable -Lines $html -Headers @((T 'col.device'), (T 'col.class'), (T 'rep.colBefore'), (T 'rep.colStep'), (T 'rep.result'), (T 'rep.colAfter')) -Rows $fRows
        $null = $html.Add('<div class="small">' + (Html-Text (T 'rep.fixNote')) + '</div>')
    }

    # All devices
    $null = $html.Add('<h2>' + (Html-Text (T 'rep.allTitle')) + '</h2>')
    $dRows = New-Object System.Collections.ArrayList
    foreach ($d in $devices) {
        $pageCell = @{ Raw = '<span class="dim">-</span>' }
        if ($d.VendorUrl) {
            $pageCell = @{ Raw = ('<a href="' + (Html-Text $d.VendorUrl) + '" target="_blank">' + (Html-Text ([string]$d.Vendor)) + '</a>') }
        } elseif ($d.Vendor) {
            $pageCell = [string]$d.Vendor + ' (' + (T 'rep.maker') + ')'
        }
        $null = $dRows.Add(@(
            [string]$d.Name,
            [string]$d.Class,
            (Get-StatusCell $d.Status),
            [string]$d.Version,
            [string]$d.Date,
            [string]$d.Provider,
            [string]$d.Inf,
            $pageCell
        ))
    }
    Add-HtmlTable -Lines $html -Headers @((T 'col.device'), (T 'col.class'), (T 'col.status'), (T 'col.drvVersion'), (T 'col.date'), (T 'col.provider'), (T 'rep.colInf'), (T 'rep.colPage')) -Rows $dRows
    $null = $html.Add('<div class="small">' + (Html-Text (T 'rep.allNote')) + '</div>')

    # Vendor pages
    $null = $html.Add('<h2>' + (Html-Text (T 'rep.vendorTitle')) + '</h2>')
    $null = $html.Add('<div class="small">' + (Html-Text (T 'rep.vendorNote')) + '</div>')
    $vRows = New-Object System.Collections.ArrayList
    foreach ($l in $links) {
        $cell = @{ Raw = ('<a href="' + (Html-Text $l.Url) + '" target="_blank">' + (Html-Text $l.Label) + '</a>') }
        $null = $vRows.Add(@([string]$l.Hardware, [string]$l.Current, [string]$l.Source, $cell))
    }
    Add-HtmlTable -Lines $html -Headers @((T 'rep.colHardware'), (T 'rep.colCurrent'), (T 'rep.colSource'), (T 'rep.colPage')) -Rows $vRows

    # Health check, drawn as cards: one verdict line first, then one card per section
    $health = $State['Health']
    if ($null -eq $health) {
        try { $health = Get-HealthReport; $State['Health'] = $health } catch { $health = $null }
    }
    $null = $html.Add('<h2>' + (Html-Text (T 'rep.healthTitle')) + '</h2>')
    if ($null -ne $health) {
        $fr = $null
        try { $fr = $health.freezes } catch { $fr = $null }
        if ($null -eq $fr) { try { $fr = $State['Freezes'] } catch { $fr = $null } }
        $mnt = $null
        try { $mnt = $State['Maintenance'] } catch { $mnt = $null }
        $model = $null
        try { $model = Get-HealthModel -H $health -F $fr -M $mnt } catch { $model = $null }
        if ($null -ne $model) {
            Add-HealthCardsHtml -Lines $html -Model $model
        } else {
            $null = $html.Add('<div class="box">' + (Html-Text (T 'diag.notAvailable')) + '</div>')
        }
        $null = $html.Add('<div class="small">' + (Html-Text (T 'vd.readonly')) + ' ' + (Html-Text (T 'rep.healthNote')) + '</div>')
    } else {
        $null = $html.Add('<div class="box">' + (Html-Text (T 'diag.notAvailable')) + '</div>')
    }

    # Maintenance
    $mnt = $null
    try { $mnt = $State['Maintenance'] } catch { $mnt = $null }
    if ($null -ne $mnt) {
        $mRepair = $null
        $mClean = $null
        try { $mRepair = $mnt['repair'] } catch { $mRepair = $null }
        try { $mClean = $mnt['cleanup'] } catch { $mClean = $null }
        $mWu = $null
        try { $mWu = $mnt['wu'] } catch { $mWu = $null }
        if ($null -ne $mRepair -or $null -ne $mClean -or $null -ne $mWu) {
            $null = $html.Add('<h2>' + (Html-Text (T 'mnt.reportTitle')) + '</h2>')
        }
        if ($null -ne $mRepair) {
            $null = $html.Add('<h3>' + (Html-Text (T 'mnt.files')) + '</h3>')
            $mrRows = New-Object System.Collections.ArrayList
            foreach ($st in @($mRepair.steps)) {
                $label = [string]$st.id
                if ($label -eq 'chkdsk') { $label = (T 'mnt.disk') }
                if ($label -eq 'dism') { $label = (T 'mnt.dism') }
                if ($label -eq 'sfc') { $label = (T 'mnt.sfc') }
                $res = (T 'mnt.stepFailed')
                if ([bool]$st.ok) { $res = (T 'mnt.stepOk') }
                if ([int]$st.code -eq -1 -and -not [bool]$st.ok) { $res = (T 'mnt.stepSkipped') }
                # the meaning is worked out again here, so it follows the language
                # the report is written in, not the one the step ran in
                $meaning = (Get-ExitMeaning -Step ([string]$st.id) -Code ([int]$st.code))
                if (-not $meaning) { $meaning = [string]$st.meaning }
                $null = $mrRows.Add(@(
                    $label,
                    [string]$st.command,
                    [string]$st.code,
                    $meaning,
                    $res
                ))
            }
            Add-HtmlTable -Lines $html -Headers @((T 'mnt.colStep'), 'Command', (T 'mnt.colCode'), (T 'mnt.colMeaning'), (T 'mnt.colResult')) -Rows $mrRows
        }

        if ($null -ne $mWu) {
            $null = $html.Add('<h3>' + (Html-Text (T 'wu.title')) + '</h3>')
            $mwRows = New-Object System.Collections.ArrayList
            foreach ($sv in @($mWu.services)) {
                $phase = (T 'rep.colBefore')
                if ([string]$sv.phase -eq 'after') { $phase = (T 'rep.colAfter') }
                $null = $mwRows.Add(@([string]$sv.name, $phase, [string]$sv.state))
            }
            if ($mwRows.Count -gt 0) {
                Add-HtmlTable -Lines $html -Headers @((T 'mnt.colName'), (T 'mnt.colStep'), (T 'mnt.colResult')) -Rows $mwRows
            }
            $mfRows = New-Object System.Collections.ArrayList
            foreach ($fd in @($mWu.folders)) {
                $what = (T 'wu.folderMissing')
                if ([bool]$fd.ok) { $what = [string]$fd.target }
                if ([string]$fd.error -and [string]$fd.error -ne 'missing') { $what = [string]$fd.error }
                $null = $mfRows.Add(@([string]$fd.path, $what))
            }
            if ($mfRows.Count -gt 0) {
                Add-HtmlTable -Lines $html -Headers @((T 'rep.folder'), (T 'mnt.colResult')) -Rows $mfRows
            }
        }
        if ($null -ne $mClean) {
            $null = $html.Add('<h3>' + (Html-Text (T 'mnt.cleanupTitle')) + '</h3>')
            $null = $html.Add('<div class="box">' + (Html-Text (T-Fmt 'mnt.freedLine' @([string]$mClean.files, (Get-SizeText ([int64]$mClean.freed)), [string]$mClean.skipped))) + '</div>')
            $mcRows = New-Object System.Collections.ArrayList
            foreach ($it in @($mClean.items)) {
                $lbl = [string]$it.label
                $lk = Get-CleanupLabelKey ([string]$it.id)
                if ($lk) { $lbl = (T $lk) }
                $null = $mcRows.Add(@($lbl, [string]$it.files, (Get-SizeText ([int64]$it.freed)), [string]$it.skipped))
            }
            if ($mcRows.Count -gt 0) {
                Add-HtmlTable -Lines $html -Headers @((T 'mnt.colItem'), (T 'mnt.colFiles'), (T 'mnt.colSize'), (T 'mnt.colResult')) -Rows $mcRows
            }
        }
    }

    # Diagnostics
    $null = $html.Add('<h2>' + (Html-Text (T 'rep.diagTitle')) + '</h2>')
    $diag = New-Object System.Collections.ArrayList
    foreach ($p in $policy) {
        $null = $diag.Add(@([string]$p.Name, [string]$p.Value, [string]$p.Meaning))
    }
    if ($wuInfo) {
        $null = $diag.Add(@((T 'rep.diagWuSearch'), [string]$wuInfo['criteria'], (T 'rep.diagWuSearchWhy')))
        if ($wuInfo['error']) { $null = $diag.Add(@((T 'rep.diagWuMsg'), [string]$wuInfo['error'], (T 'rep.diagWuMsgWhy'))) }
    }
    $null = $diag.Add(@((T 'rep.diagWuItems'), [string]$State['WuRawCount'], (T 'rep.diagWuItemsWhy')))
    $null = $diag.Add(@((T 'rep.diagVersion'), [string]$ScriptVersion, (T 'rep.diagVersionWhy')))
    $up = $State['UpdateInfo']
    if ($up) {
        $null = $diag.Add(@((T 'rep.diagLatest'), [string]$up['latest'], (T-Fmt 'rep.diagLatestWhy' @([string]$up['checkedAt']))))
    }
    $logPathText = [string]$script:LogPath
    if (-not $logPathText) { $logPathText = (T 'rep.noLog') }
    $null = $diag.Add(@((T 'rep.diagLog'), $logPathText, (T 'rep.diagLogWhy')))
    Add-HtmlTable -Lines $html -Headers @((T 'rep.item'), (T 'rep.value'), (T 'rep.colMeaning')) -Rows $diag

    if ($script:Warnings.Count -gt 0) {
        $null = $html.Add('<h2>' + (Html-Text (T 'rep.warnTitle')) + '</h2><ul>')
        foreach ($w in $script:Warnings) { $null = $html.Add('<li>' + (Html-Text $w) + '</li>') }
        $null = $html.Add('</ul>')
    }

    # Limits
    $null = $html.Add('<h2>' + (Html-Text (T 'rep.limitsTitle')) + '</h2>')
    $null = $html.Add('<ul>')
    foreach ($lk in @('rep.limit1', 'rep.limit2', 'rep.limit3', 'rep.limit4', 'rep.limit5', 'rep.limit6', 'rep.limit7')) {
        $null = $html.Add('<li>' + (Html-Text (T $lk)) + '</li>')
    }
    $null = $html.Add('</ul>')

    # Log
    $null = $html.Add('<h2>' + (Html-Text (T 'rep.logTitle')) + '</h2><pre>')
    foreach ($line in $script:LogLines) { $null = $html.Add((Html-Text $line)) }
    $null = $html.Add('</pre>')
    $null = $html.Add('<div class="small">' + (T-Fmt 'rep.footer' @($ScriptVersion, (Html-Text ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))))) + '</div>')
    $null = $html.Add('</body></html>')

    $htmlPath = Join-Path $OutDir ('driver-report-' + $Stamp + '.html')
    $enc = New-Object System.Text.UTF8Encoding($true)
    try {
        [System.IO.File]::WriteAllText($htmlPath, ($html -join "`r`n"), $enc)
        Ok-Line ('Report written: ' + $htmlPath)
    } catch {
        Warn-Line ('Could not write the HTML report: ' + $_.Exception.Message)
    }

    # plain text log
    $txt = New-Object System.Collections.ArrayList
    $null = $txt.Add('PC Care ' + $ScriptVersion + ' - run log')
    $null = $txt.Add('Started : ' + $StartedAt.ToString('yyyy-MM-dd HH:mm:ss'))
    $null = $txt.Add('Machine : ' + $sys.Machine + '  (' + $sys.Maker + ' ' + $sys.ModelExact + ')')
    if ($sys.Serial) { $null = $txt.Add('Serial  : ' + [string]$sys.Serial) }
    $null = $txt.Add('Windows : ' + $sys.OS)
    $null = $txt.Add('Mode    : ' + $mode)
    $null = $txt.Add('Devices : ' + [string]$devices.Count + '   Problems: ' + [string]$problems.Count + '   Updates: ' + [string]$updates.Count)
    if ($bk) {
        $null = $txt.Add('Backup  : ' + [string]$bk.folder + '  (' + [string]$bk.files + ' driver package(s), ' + (Get-SizeText $bk.size) + ')')
        $null = $txt.Add('Restore : ' + [string]$bk.restorePoint)
    }
    $null = $txt.Add('')
    $null = $txt.Add('--- Driver updates offered by Windows Update ---')
    if ($updates.Count -eq 0) { $null = $txt.Add('(none)') }
    foreach ($u in $updates) {
        $null = $txt.Add('[' + [string]$u.Index + '] ' + [string]$u.Title + '  version ' + [string]$u.Version + '  ' + [string]$u.SizeText)
    }
    $null = $txt.Add('')
    $null = $txt.Add('--- Install results ---')
    if ($results.Count -eq 0) { $null = $txt.Add('(nothing was installed in this run)') }
    foreach ($r in $results) {
        $null = $txt.Add([string]$r['title'] + '  ->  ' + [string]$r['install'] + '  ' + [string]$r['hresult'] + '  ' + [string]$r['note'])
    }
    $null = $txt.Add('')
    $null = $txt.Add('--- Device fix attempts ---')
    $fixesTxt = $State['FixAttempts']
    if ($null -eq $fixesTxt -or $fixesTxt.Count -eq 0) { $null = $txt.Add('(no fix was attempted in this run)') }
    if ($null -ne $fixesTxt) {
        foreach ($fx in $fixesTxt) {
            $null = $txt.Add([string]$fx['device'] + '  ' + [string]$fx['before'] + '  ->  ' + [string]$fx['action'] + '  ->  ' + [string]$fx['after'] + '  (' + [string]$fx['result'] + ')')
        }
    }
    $null = $txt.Add('')
    $null = $txt.Add('--- Devices ---')
    foreach ($d in $devices) {
        $null = $txt.Add(([string]$d.Class).PadRight(18) + ([string]$d.Status).PadRight(9) + ([string]$d.Version).PadRight(22) + ([string]$d.Date).PadRight(12) + ([string]$d.Provider).PadRight(24) + [string]$d.Name)
    }
    $null = $txt.Add('')
    $null = $txt.Add('--- Log ---')
    foreach ($line in $script:LogLines) { $null = $txt.Add($line) }

    $txtPath = Join-Path $OutDir ('driver-report-' + $Stamp + '.txt')
    try {
        [System.IO.File]::WriteAllText($txtPath, ($txt -join "`r`n"), $enc)
    } catch { }

    $State['ReportPath'] = $htmlPath

    if ($OpenReport) {
        try { Start-Process -FilePath $htmlPath | Out-Null } catch { }
    }

    return $htmlPath
}

function Invoke-BuildExe {
    $script:BuildExitCode = 1
    $here = ''
    if ($PSCommandPath) { $here = Split-Path -Parent $PSCommandPath } else { $here = (Get-Location).Path }
    $src = Join-Path $here 'PCCare.ps1'
    $out = Join-Path $here 'PCCare.exe'

    Write-Host ''
    Write-Host 'PC Care - build PCCare.exe' -ForegroundColor Cyan
    Write-Host ('-' * 70) -ForegroundColor DarkGray
    Write-Host 'Builds PCCare.exe next to these files. You only need to do this once.'
    Write-Host 'It downloads the ps2exe module from the official Microsoft PowerShell Gallery'
    Write-Host '(powershellgallery.com) and installs it for the current user only.'
    Write-Host 'No administrator rights are needed and nothing else on the PC is changed.'
    Write-Host ''

    if (-not (Test-Path -LiteralPath $src)) {
        Write-Host ('PCCare.ps1 was not found here: ' + $src) -ForegroundColor Red
        Log-Line ('build: PCCare.ps1 not found next to the build file: ' + $src)
        return
    }

    Write-Host ('PowerShell : ' + $PSVersionTable.PSVersion.ToString())
    Write-Host ('Source     : ' + $src)
    Write-Host ('Output     : ' + $out)
    Write-Host ''

    try {
        $proto = [Net.ServicePointManager]::SecurityProtocol
        [Net.ServicePointManager]::SecurityProtocol = $proto -bor [Net.SecurityProtocolType]::Tls12
    } catch { }

    Write-Host '[1/4] NuGet package provider...'
    $nugetOk = $false
    try { if (Get-PackageProvider -Name NuGet -ErrorAction Stop) { $nugetOk = $true } } catch { $nugetOk = $false }
    if (-not $nugetOk) {
        Write-Host '      not installed yet, installing it for the current user...'
        try {
            $null = Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope CurrentUser -ErrorAction Stop
            $nugetOk = $true
        } catch {
            try {
                $null = Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -ErrorAction Stop
                $nugetOk = $true
            } catch {
                Write-Host ('      could not install NuGet: ' + $_.Exception.Message) -ForegroundColor Red
                Log-Line ('build: could not install the NuGet provider: ' + $_.Exception.Message)
                Write-Host '      Without it the module cannot be downloaded. Check the internet connection,'
                Write-Host '      a proxy, or a firewall that blocks powershellgallery.com.'
                return
            }
        }
    }
    Write-Host '      ok'

    Write-Host '[2/4] PowerShell Gallery...'
    $repo = $null
    try { $repo = Get-PSRepository -Name PSGallery -ErrorAction Stop } catch { $repo = $null }
    if ($null -eq $repo) {
        try {
            Register-PSRepository -Default -ErrorAction Stop
            $repo = Get-PSRepository -Name PSGallery -ErrorAction Stop
        } catch { $repo = $null }
    }
    if ($null -eq $repo) {
        Write-Host '      PSGallery is not registered on this PC and could not be added.' -ForegroundColor Red
        Log-Line 'build: PSGallery is not registered and could not be added'
        Write-Host '      In PowerShell run: Register-PSRepository -Default'
        return
    }
    try {
        if ([string]$repo.InstallationPolicy -ne 'Trusted') {
            Set-PSRepository -Name PSGallery -InstallationPolicy Trusted -ErrorAction Stop
            Write-Host '      marked PSGallery as trusted for this user, so it does not ask every time'
        }
    } catch { }
    Write-Host '      ok'

    Write-Host '[3/4] ps2exe module...'
    $mod = $null
    try { $mod = Get-Module -ListAvailable -Name ps2exe -ErrorAction SilentlyContinue } catch { $mod = $null }
    if (-not $mod) {
        Write-Host '      not installed yet, downloading it for the current user...'
        try {
            Install-Module -Name ps2exe -Scope CurrentUser -Force -AllowClobber -Confirm:$false -ErrorAction Stop
        } catch {
            Write-Host ('      install failed: ' + $_.Exception.Message) -ForegroundColor Red
            Log-Line ('build: ps2exe install failed: ' + $_.Exception.Message)
            Write-Host '      If it mentions the gallery or the network, powershellgallery.com is blocked here.'
            Write-Host '      If it mentions ExecutionPolicy, open a normal PowerShell window and run:'
            Write-Host '        Install-Module ps2exe -Scope CurrentUser -Force'
            return
        }
    }
    try { Import-Module ps2exe -ErrorAction Stop } catch {
        Write-Host ('      the module is installed but could not be loaded: ' + $_.Exception.Message) -ForegroundColor Red
        Log-Line ('build: ps2exe could not be loaded: ' + $_.Exception.Message)
        return
    }
    $cmd = Get-Command Invoke-PS2EXE -ErrorAction SilentlyContinue
    if (-not $cmd) { $cmd = Get-Command ps2exe -ErrorAction SilentlyContinue }
    if (-not $cmd) {
        Write-Host '      the module loaded but Invoke-PS2EXE is not there.' -ForegroundColor Red
        Log-Line 'build: the ps2exe module has no Invoke-PS2EXE command'
        return
    }
    Write-Host '      ok'

    Write-Host '[4/4] Compiling...'
    $ver4 = Get-FourPartVersion $ScriptVersion

    $icoFile = ''
    $icoTry = Join-Path $here 'PCCare.ico'
    if (Test-Path -LiteralPath $icoTry) { $icoFile = $icoTry }

    Write-Host ('      version ' + $ver4)

    $built = $false
    try {
        $full = @{ inputFile = $src; outputFile = $out; noConsole = $true; sta = $true; title = 'PC Care'; description = 'Devices, drivers and fixes for this Windows PC'; product = 'PC Care'; version = $ver4 }
        if ($icoFile) { $full['iconFile'] = $icoFile }
        Invoke-PS2EXE @full
        $built = $true
    } catch {
        Write-Host ('      first attempt failed: ' + $_.Exception.Message)
        Write-Host '      retrying with the minimum options...'
        try {
            $minimal = @{ inputFile = $src; outputFile = $out; noConsole = $true; sta = $true; version = $ver4; title = 'PC Care'; product = 'PC Care' }
            if ($icoFile) { $minimal['iconFile'] = $icoFile }
            Invoke-PS2EXE @minimal
            $built = $true
        } catch {
            Write-Host ('      build failed: ' + $_.Exception.Message) -ForegroundColor Red
            Log-Line ('build: compile failed: ' + $_.Exception.Message)
            Write-Host '      The compiler needs .NET Framework 4.x, which is part of Windows 10 and 11.'
            return
        }
    }

    if (-not (Test-Path -LiteralPath $out)) {
        Write-Host '      the compiler reported success but no exe was written.' -ForegroundColor Red
        Log-Line 'build: the compiler reported success but no exe was written'
        return
    }

    $size = 0
    try { $size = (Get-Item -LiteralPath $out).Length } catch { $size = 0 }
    $sizeKb = '?'
    try { $sizeKb = ([math]::Round($size / 1KB, 0)).ToString() } catch { $sizeKb = '?' }

    Write-Host ''
    Write-Host ('Done: ' + $out) -ForegroundColor Green
    Log-Line ('build: ok, exe written to ' + $out)
    Write-Host ('Size: ' + $sizeKb + ' KB')
    Write-Host ''
    Write-Host 'From now on double-click PCCare.exe.'
    Write-Host 'Keep PCCare.ps1 in the same folder: the exe uses it for the background'
    Write-Host 'scan and for the install step.'
    Write-Host 'The ps2exe module stays installed for this user. To remove it:'
    Write-Host '  Uninstall-Module ps2exe'
    $script:BuildExitCode = 0
}

# =====================================================================
# Worker mode: background search / install, writes a JSON result file
# =====================================================================
if ($Mode -eq 'Worker') {
    Initialize-Language
    Initialize-Log -Role ('worker-' + ([string]$WorkerTask).ToLowerInvariant())
    Log-Line ('worker start: task ' + [string]$WorkerTask)
    $payload = $null
    try {
        if ($WorkerTask -eq 'Install') {
            $payload = Invoke-WorkerInstall -PicksPath $PickFile
        } elseif ($WorkerTask -eq 'Backup') {
            $payload = Invoke-WorkerBackup
        } elseif ($WorkerTask -eq 'DeviceFix') {
            $payload = Invoke-WorkerDeviceFix -PickPath $PickFile
        } elseif ($WorkerTask -eq 'UpdateCheck') {
            $payload = Invoke-WorkerUpdateCheck -CheckOnly:$CheckOnly
        } elseif ($WorkerTask -eq 'Health') {
            $payload = Invoke-WorkerHealth
        } elseif ($WorkerTask -eq 'CleanupScan') {
            $payload = Invoke-WorkerCleanupScan
        } elseif ($WorkerTask -eq 'CleanupRun') {
            $payload = Invoke-WorkerCleanupRun -PickPath $PickFile
        } elseif ($WorkerTask -eq 'Repair') {
            $payload = Invoke-WorkerRepair -PickPath $PickFile -LogPath ($OutFile + '.log')
        } elseif ($WorkerTask -eq 'WuRepair') {
            $payload = Invoke-WorkerWuRepair -PickPath $PickFile
        } else {
            $payload = Invoke-WorkerSearch
        }
    } catch {
        $payload = @{ ok = $false; error = [string]$_.Exception.Message; criteria = ''; rawCount = 0; items = @(); results = @(); rebootRequired = $false }
    }
    try { Write-WorkerFile -Path $OutFile -Payload $payload } catch {
        Log-Line ('worker could not write its result file: ' + $_.Exception.Message)
    }
    Log-Line ('worker done: task ' + [string]$WorkerTask)
    exit 0
}

# =====================================================================
# Launch mode: start the window with no console at all, and still report failure
# =====================================================================
if ($Mode -eq 'Launch') {
    Initialize-Log -Role 'launch'
    Log-Line 'launch: starting the window'
    $crashLog = ''
    try { $crashLog = Join-Path ([Environment]::GetFolderPath('Desktop')) 'pc-care-error.txt' } catch { $crashLog = '' }
    if ($crashLog) {
        try { if (Test-Path -LiteralPath $crashLog) { Remove-Item -LiteralPath $crashLog -Force -ErrorAction SilentlyContinue } } catch { }
    }

    $selfPath = Get-SelfPath
    $inner = '-NoProfile -ExecutionPolicy Bypass -STA -File "' + $selfPath + '" -Mode Gui'
    $innerExe = ''
    if ($selfPath -and ($selfPath -like '*.exe')) { $innerExe = $selfPath }
    $rc = 1
    $startError = ''
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        if ($innerExe) {
            $psi.FileName = $innerExe
            $psi.Arguments = ''
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            try { $psi.EnvironmentVariables['DRIVERTOOL_MODE'] = 'Gui' } catch { }
        } else {
            $psi.FileName = 'powershell.exe'
            $psi.Arguments = $inner
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
        }
        try { $psi.WorkingDirectory = (Split-Path -Parent $PSCommandPath) } catch { }
        $proc = [System.Diagnostics.Process]::Start($psi)
        if ($proc) {
            $proc.WaitForExit()
            try { $rc = [int]$proc.ExitCode } catch { $rc = 1 }
        }
    } catch {
        $startError = [string]$_.Exception.Message
        $rc = 1
    }

    if ($rc -ne 0) {
        $detail = ''
        $alreadyShown = $false
        if ($crashLog) {
            try { if (Test-Path -LiteralPath $crashLog) { $detail = [System.IO.File]::ReadAllText($crashLog) } } catch { $detail = '' }
        }
        if ($detail -and ($detail -like '*shown-to-user: yes*')) { $alreadyShown = $true }
        if (-not $alreadyShown) {
            if ($detail) {
                $lines = @($detail -split "`r`n")
                if ($lines.Count -gt 6) {
                    $detail = ($lines[0..5] -join "`r`n") + "`r`n" + '(full text in pc-care-error.txt on the Desktop)'
                }
            } else {
                $detail = 'PC Care could not open its window.'
                if ($startError) { $detail = $detail + "`r`n`r`n" + $startError }
                $detail = $detail + "`r`n`r`nTo see the exact message, run this in a PowerShell window:" + "`r`n" + 'powershell -NoProfile -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" -Mode Gui'
            }
            try {
                Add-Type -AssemblyName System.Windows.Forms
                [System.Windows.Forms.MessageBox]::Show($detail, 'PC Care', 'OK', 'Error') | Out-Null
            } catch { }
        }
    }
    Log-Line ('launch: window exited with code ' + [string]$rc)
    exit 0
}

# =====================================================================
# Build mode: compile PCCare.exe once, on this PC
# =====================================================================
if ($Mode -eq 'Build') {
    Initialize-Log -Role 'build'
    Log-Line ('build: started from ' + [string]$PSCommandPath)
    try { Invoke-BuildExe } catch { Log-Line ('build: exception ' + $_.Exception.Message) }
    Log-Line ('build: finished with code ' + [string]$script:BuildExitCode)
    exit $script:BuildExitCode
}

# =====================================================================
# Anything that goes wrong from here on: log it, show it, never fail silently
# =====================================================================
trap {
    $msg = [string]$_.Exception.Message
    Log-Line ('FATAL: ' + $msg + ' | ' + [string]$_.ScriptStackTrace)
    if ($script:RenderMode) {
        # a runner has nobody to dismiss a dialog, so the failure is the exit code
        Write-Host ('RENDER FAILED: ' + $msg)
        Write-Host ('  at: ' + [string]$_.ScriptStackTrace)
        exit 2
    }
    $shown = 'no'
    try {
        [System.Windows.Forms.MessageBox]::Show(('PC Care stopped.' + "`r`n`r`n" + $msg), 'PC Care', 'OK', 'Error') | Out-Null
        $shown = 'yes'
    } catch { }
    try {
        $logPath = Join-Path ([Environment]::GetFolderPath('Desktop')) 'pc-care-error.txt'
        [System.IO.File]::WriteAllText($logPath, ('PC Care stopped.' + "`r`n" + $msg + "`r`n`r`nshown-to-user: " + $shown + "`r`n" + [string]$_.ScriptStackTrace))
    } catch { }
    exit 1
}

# =====================================================================
# Administrator rights: one test, once, before the window opens and before
# anything reads a disk. This is the only place that asks. When Windows
# already started this program with the rights, nothing happens here.
# =====================================================================
if ($Mode -eq 'Gui') {
    Initialize-Log -Role 'elevate'
    $elev = $null
    try {
        $elev = Invoke-SelfElevation -Relaunched:$Relaunched
    } catch {
        $why = ''
        try { $why = (Get-OneLine $_.Exception.Message) } catch { $why = 'unknown error' }
        $elev = @{ action = 'continue'; why = 'the administrator step failed (' + $why + '), so this copy carries on without the rights' }
        Log-Line ('administrator: ' + [string]$elev.why)
    }
    if ($null -ne $elev) {
        $why = ''
        try { $why = [string]$elev.why } catch { $why = '' }
        if ($why) { Log-Line ('administrator: ' + $why) }
        if ([string]$elev.action -eq 'relaunch') { exit 0 }
    }
}

# =====================================================================
# One window at a time. The watchdog and the background workers run the same
# program, so only the window takes this lock.
# =====================================================================
$script:SingleInstance = $null
if ($Mode -eq 'Gui') {
    $gotLock = $true
    try {
        $created = $false
        $m = [System.Threading.Mutex]::new($true, 'Local\DriverTool.OneWindow', [ref]$created)
        $script:SingleInstance = $m
        $gotLock = [bool]$created
    } catch { $gotLock = $true }

    if (-not $gotLock) {
        Log-Line 'another window is already open, bringing it to the front'
        $brought = $false
        try {
            $sig = '[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd); [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);'
            try { Add-Type -Namespace DriverTool -Name Window -MemberDefinition $sig -ErrorAction Stop } catch { }
            $others = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Id -ne $PID -and $_.MainWindowHandle -ne 0 -and $_.MainWindowTitle -eq 'PC Care' })
            foreach ($p in $others) {
                try { [DriverTool.Window]::ShowWindow($p.MainWindowHandle, 9) | Out-Null } catch { }
                try { [DriverTool.Window]::SetForegroundWindow($p.MainWindowHandle) | Out-Null } catch { }
                $brought = $true
                Log-Line ('brought forward the window of pid ' + [string]$p.Id)
                break
            }
        } catch { $brought = $false }

        $msg = 'PC Care is already open.'
        if ($brought) { $msg = $msg + "`r`n`r`n" + 'That window has been brought to the front.' }
        else { $msg = $msg + "`r`n`r`n" + 'Look for it on the taskbar.' }
        try {
            Add-Type -AssemblyName System.Windows.Forms
            [System.Windows.Forms.MessageBox]::Show($msg, 'PC Care', 'OK', 'Information') | Out-Null
        } catch { }
        exit 0
    }
}

# =====================================================================
# Window
# =====================================================================
$S = @{}
$S['Busy'] = $false
$S['Sys'] = $null
$S['Devices'] = @()
$S['Updates'] = New-Object System.Collections.ArrayList
$S['InstallResults'] = New-Object System.Collections.ArrayList
$S['Changes'] = New-Object System.Collections.ArrayList
$S['WuInfo'] = $null
$S['WuRawCount'] = 0
$S['Mode'] = 'Scan'
$S['ReportPath'] = ''
$S['WorkerOut'] = ''
$S['WorkerKind'] = ''
$S['WorkerStart'] = Get-Date
$S['Timer'] = $null
$S['Before'] = @()
$S['Backup'] = $null
$S['PickPath'] = ''
$S['FixAttempts'] = New-Object System.Collections.ArrayList
$S['WorkerProc'] = $null
$S['UpdateInfo'] = $null
$S['UpdateOut'] = ''
$S['UpdateTimer'] = $null
$S['OutDir'] = Get-OutDir
$S['Stamp'] = $Stamp
$S['Shown'] = 0
$S['ScriptPath'] = Get-WorkerScript
$S['Health'] = $null
$S['Freezes'] = $null
$S['Maintenance'] = $null

Initialize-Language

$logRole = 'gui'
if ($script:RenderMode) { $logRole = 'render' }
Initialize-Log -Role $logRole -Rotate
try { Remove-StaleUpdateFiles } catch { }
Log-Line ('run start: version ' + $ScriptVersion + '; windows ' + [Environment]::OSVersion.Version.ToString() + '; powershell ' + $PSVersionTable.PSVersion.ToString() + '; admin ' + [string](Test-Admin) + '; pid ' + [string]$PID)
Log-Line ('log file: ' + [string]$script:LogPath)

try {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
} catch {
    Log-Line ('ERROR loading the Windows interface: ' + $_.Exception.Message)
    try {
        $errPath = Join-Path $S['OutDir'] 'pc-care-error.txt'
        [System.IO.File]::WriteAllText($errPath, 'PC Care could not load the Windows interface.' + "`r`n" + [string]$_.Exception.Message)
    } catch { }
    exit 1
}

[System.Windows.Forms.Application]::EnableVisualStyles()
try { [System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false) } catch { }

# ------------------------------------------------------------------ the shell
# One window: a header, a tab strip, a body and a footer. Every screen lives
# inside this frame. A screen that cannot be drawn shows a fallback in its own
# tab and leaves the rest of the window working.
$arUi = Test-ArabicMode
$uiCol = @{
    bg      = [System.Drawing.Color]::FromArgb(244, 246, 248)
    surface = [System.Drawing.Color]::White
    line    = [System.Drawing.Color]::FromArgb(229, 231, 235)
    text    = [System.Drawing.Color]::FromArgb(17, 24, 39)
    muted   = [System.Drawing.Color]::FromArgb(107, 114, 128)
    blue    = [System.Drawing.Color]::FromArgb(37, 99, 235)
    pillBg  = [System.Drawing.Color]::FromArgb(238, 242, 255)
    pillFg  = [System.Drawing.Color]::FromArgb(55, 48, 163)
}

function New-UiRoundPath {
    param([int]$W, [int]$H, [int]$R)
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = [int]($R * 2)
    if ($d -lt 2) { $d = 2 }
    $w = $W - 1
    $h = $H - 1
    if ($w -le ($d + 2)) { $d = [int][math]::Max(2, ($w - 2)) }
    if ($h -le ($d + 2)) { $d = [int][math]::Max(2, ($h - 2)) }
    $path.AddArc(0, 0, $d, $d, 180, 90)
    $path.AddArc(($w - $d), 0, $d, $d, 270, 90)
    $path.AddArc(($w - $d), ($h - $d), $d, $d, 0, 90)
    $path.AddArc(0, ($h - $d), $d, $d, 90, 90)
    $path.CloseFigure()
    return $path
}

function New-UiCard {
    param([string]$Title, [int]$X, [int]$Y, [int]$W, [int]$H, [string]$Note = '')
    $c = New-Object System.Windows.Forms.Panel
    $c.Location = New-Object System.Drawing.Point($X, $Y)
    $c.Size = New-Object System.Drawing.Size($W, $H)
    $c.BackColor = [System.Drawing.Color]::White
    $c.Add_Paint({
        param($s, $e)
        try {
            $g = $e.Graphics
            $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
            $path = New-UiRoundPath -W $s.Width -H $s.Height -R 10
            $br = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
            $g.FillPath($br, $path)
            $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(229, 231, 235), 1)
            $g.DrawPath($pen, $path)
            $br.Dispose()
            $pen.Dispose()
            $path.Dispose()
        } catch { }
    })
    if ($Title) {
        $t = New-Object System.Windows.Forms.Label
        $t.Text = $Title
        $t.Font = New-Object System.Drawing.Font('Segoe UI', 10, [System.Drawing.FontStyle]::Bold)
        $t.ForeColor = [System.Drawing.Color]::FromArgb(17, 24, 39)
        $t.AutoSize = $false
        $t.Location = New-Object System.Drawing.Point(16, 12)
        $t.Size = New-Object System.Drawing.Size(($W - 32), 22)
        $t.TextAlign = 'MiddleLeft'
        # in a right-to-left control WinForms mirrors the alignment, so the
        # value that puts the text on the right is MiddleLeft, not MiddleRight
        if ($arUi) { $t.TextAlign = 'MiddleLeft' }
        $c.Controls.Add($t)
    }
    if ($Note) {
        $n = New-Object System.Windows.Forms.Label
        $n.Text = $Note
        $n.Font = New-Object System.Drawing.Font('Segoe UI', 8.5)
        $n.ForeColor = [System.Drawing.Color]::FromArgb(107, 114, 128)
        $n.AutoSize = $false
        $n.Location = New-Object System.Drawing.Point(16, 12)
        $n.Size = New-Object System.Drawing.Size(($W - 32), 22)
        $n.TextAlign = 'MiddleRight'
        if ($arUi) { $n.TextAlign = 'MiddleLeft' }
        $c.Controls.Add($n)
    }
    return $c
}

function New-UiButton {
    param([string]$Text, [int]$X, [int]$Y, [int]$W, [int]$H, [switch]$Primary, [switch]$Quiet)
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $Text
    $b.Location = New-Object System.Drawing.Point($X, $Y)
    $b.Size = New-Object System.Drawing.Size($W, $H)
    $b.FlatStyle = 'Flat'
    $b.FlatAppearance.BorderSize = 1
    $b.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(215, 219, 224)
    $b.BackColor = [System.Drawing.Color]::White
    $b.ForeColor = [System.Drawing.Color]::FromArgb(17, 24, 39)
    $b.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    if ($Primary) {
        $b.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
        $b.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
        $b.ForeColor = [System.Drawing.Color]::White
        $b.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    }
    if ($Quiet) {
        $b.FlatAppearance.BorderSize = 0
        $b.BackColor = [System.Drawing.Color]::White
        $b.ForeColor = [System.Drawing.Color]::FromArgb(75, 85, 99)
    }
    $b.Cursor = 'Hand'
    return $b
}

$form = New-Object System.Windows.Forms.Form
$form.Text = 'PC Care'
$form.ClientSize = New-Object System.Drawing.Size(980, 720)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedSingle'
$form.MaximizeBox = $false
$form.ShowInTaskbar = $true
$form.WindowState = 'Normal'
$form.BackColor = $uiCol.bg
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9)
if ($arUi) {
    # the words alone are not a mirror: the layout has to turn round too, or the
    # eye lands on empty space on the wrong side
    try { $form.RightToLeft = 'Yes' } catch { }
    try { $form.RightToLeftLayout = $true } catch { }
}

$iconPath = Get-AppIconPath
if ($iconPath) {
    try { $form.Icon = New-Object System.Drawing.Icon($iconPath) } catch { }
} else {
    $selfExe = Get-SelfPath
    if ($selfExe -and ($selfExe -like '*.exe')) {
        try { $form.Icon = [System.Drawing.Icon]::ExtractAssociatedIcon($selfExe) } catch { }
    }
}

# ---- header: name, what this is, which machine, which build
$header = New-Object System.Windows.Forms.Panel
$header.Location = New-Object System.Drawing.Point(0, 0)
$header.Size = New-Object System.Drawing.Size(980, 64)
$header.BackColor = [System.Drawing.Color]::White
# The header is a panel of absolutely placed parts. A Panel has no
# RightToLeftLayout property at all, so the positions have to be mirrored by
# hand; asking the panel to do it does nothing, and the Arabic header then keeps
# the logo and the title on the left while the rest of the window turns round.
if ($arUi) { try { $header.RightToLeft = 'Yes' } catch { } }
$form.Controls.Add($header)

$headerLine = New-Object System.Windows.Forms.Panel
$headerLine.Location = New-Object System.Drawing.Point(0, 63)
$headerLine.Size = New-Object System.Drawing.Size(980, 1)
$headerLine.BackColor = $uiCol.line
$form.Controls.Add($headerLine)

$logo = New-Object System.Windows.Forms.Panel
$logo.Location = New-Object System.Drawing.Point(20, 15)
$logo.Size = New-Object System.Drawing.Size(34, 34)
$logo.BackColor = [System.Drawing.Color]::White
$logo.Add_Paint({
    param($s, $e)
    try {
        $g = $e.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $path = New-UiRoundPath -W $s.Width -H $s.Height -R 9
        $br = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(37, 99, 235))
        $g.FillPath($br, $path)
        $br.Dispose()
        $path.Dispose()
        $f = New-Object System.Drawing.Font('Segoe UI', 13, [System.Drawing.FontStyle]::Bold)
        $tb = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
        $sf = New-Object System.Drawing.StringFormat
        $sf.Alignment = 'Center'
        $sf.LineAlignment = 'Center'
        $g.DrawString('PC', $f, $tb, (New-Object System.Drawing.RectangleF(0, 0, $s.Width, $s.Height)), $sf)
        $f.Dispose(); $tb.Dispose(); $sf.Dispose()
    } catch { }
})
$header.Controls.Add($logo)

$lblTitle = New-Object System.Windows.Forms.Label
$lblTitle.Text = 'PC Care'
$lblTitle.ForeColor = $uiCol.text
$lblTitle.Font = New-Object System.Drawing.Font('Segoe UI', 13, [System.Drawing.FontStyle]::Bold)
$lblTitle.Location = New-Object System.Drawing.Point(64, 10)
$lblTitle.AutoSize = $true
$header.Controls.Add($lblTitle)

$lblSub = New-Object System.Windows.Forms.Label
$lblSub.Text = (T 'app.subtitle')
$lblSub.ForeColor = $uiCol.muted
$lblSub.Font = New-Object System.Drawing.Font('Segoe UI', 8.5)
$lblSub.Location = New-Object System.Drawing.Point(65, 34)
$lblSub.AutoSize = $true
$header.Controls.Add($lblSub)

# the build number is its own label, with its own room, so it can never be
# drawn over the sentence: it follows the end of the sentence in either
# direction, which in the mirrored header means to its left
$lblVersion = New-Object System.Windows.Forms.Label
$lblVersion.Text = (T-Fmt 'app.version' @($ScriptVersion))
$lblVersion.ForeColor = $uiCol.muted
$lblVersion.Font = New-Object System.Drawing.Font('Segoe UI', 8.5)
$lblVersion.AutoSize = $true
$lblVersion.Location = New-Object System.Drawing.Point(470, 34)
$header.Controls.Add($lblVersion)

$mirrorHeader = {
    # left and right are worked out from the header's own width, so the two
    # languages are the same code with one difference, and no part can end up
    # off the edge
    try {
        $w = [int]$header.ClientSize.Width
        if ($w -lt 200) { $w = 980 }
        # the language at the moment of the call, not the one the window was
        # built in: this runs again when the language changes
        $mir = (Test-ArabicMode)
        $logo.Left = (Get-HeaderX -HeaderWidth $w -Left 20 -PartWidth ([int]$logo.Width) -Mirror $mir)
        $lblTitle.Left = (Get-HeaderX -HeaderWidth $w -Left 64 -PartWidth ([int]$lblTitle.Width) -Mirror $mir)
        $lblSub.Left = (Get-HeaderX -HeaderWidth $w -Left 65 -PartWidth ([int]$lblSub.Width) -Mirror $mir)
        $lblMachine.Left = (Get-HeaderX -HeaderWidth $w -Left 700 -PartWidth ([int]$lblMachine.Width) -Mirror $mir)
        $lblUpdate.Left = (Get-HeaderX -HeaderWidth $w -Left 360 -PartWidth ([int]$lblUpdate.Width) -Mirror $mir)
        $btnDownload.Left = (Get-HeaderX -HeaderWidth $w -Left 360 -PartWidth ([int]$btnDownload.Width) -Mirror $mir)
        & $placeVersion
    } catch { }
}

$placeVersion = {
    try {
        $x = [int]$lblSub.Right + 12
        # the language now, not the one the window was built in: this is the
        # last place in the header row that read a build-time value, and after a
        # switch it put the version label past the edge, under the badge
        if (Test-ArabicMode) { $x = [int]$lblSub.Left - 12 - [int]$lblVersion.Width }
        # only when it moves, or laying the label out would ask for another
        # layout for ever
        if ([int]$lblVersion.Left -ne $x) {
            $lblVersion.Location = New-Object System.Drawing.Point($x, 34)
        }
    } catch { }
}
$header.Add_Resize({ try { & $mirrorHeader } catch { } })

$lblMachine = New-Object System.Windows.Forms.Label
$lblMachine.Text = ''
$lblMachine.ForeColor = $uiCol.pillFg
$lblMachine.BackColor = $uiCol.pillBg
$lblMachine.Font = New-Object System.Drawing.Font('Segoe UI', 8.5)
$lblMachine.TextAlign = 'MiddleCenter'
# a long machine name ends in an ellipsis inside the pill, and the whole name
# is on the tooltip, rather than running out to the edge of the window
$lblMachine.AutoEllipsis = $true
$lblMachine.Location = New-Object System.Drawing.Point(700, 20)
$lblMachine.Size = New-Object System.Drawing.Size(260, 24)
$header.Controls.Add($lblMachine)

$lblUpdate = New-Object System.Windows.Forms.Label
$lblUpdate.Text = ''
$lblUpdate.ForeColor = [System.Drawing.Color]::FromArgb(15, 122, 62)
$lblUpdate.Font = New-Object System.Drawing.Font('Segoe UI', 8.5)
$lblUpdate.Location = New-Object System.Drawing.Point(360, 34)
$lblUpdate.Size = New-Object System.Drawing.Size(300, 18)
$lblUpdate.TextAlign = 'MiddleRight'
$lblUpdate.Visible = $false
$header.Controls.Add($lblUpdate)

$btnDownload = New-Object System.Windows.Forms.Button
$btnDownload.Text = (T 'btn.download')
$btnDownload.Location = New-Object System.Drawing.Point(360, 12)
$btnDownload.Size = New-Object System.Drawing.Size(190, 24)
$btnDownload.FlatStyle = 'Flat'
$btnDownload.FlatAppearance.BorderSize = 0
$btnDownload.BackColor = [System.Drawing.Color]::FromArgb(232, 245, 236)
$btnDownload.ForeColor = [System.Drawing.Color]::FromArgb(15, 122, 62)
$btnDownload.Visible = $false
$header.Controls.Add($btnDownload)

$null = $header.PerformLayout()
& $mirrorHeader

# ---- the tab strip
$tabStrip = New-Object System.Windows.Forms.Panel
$tabStrip.Location = New-Object System.Drawing.Point(0, 64)
$tabStrip.Size = New-Object System.Drawing.Size(980, 44)
$tabStrip.BackColor = [System.Drawing.Color]::White
$form.Controls.Add($tabStrip)

$tabLine = New-Object System.Windows.Forms.Panel
$tabLine.Location = New-Object System.Drawing.Point(0, 107)
$tabLine.Size = New-Object System.Drawing.Size(980, 1)
$tabLine.BackColor = $uiCol.line
$form.Controls.Add($tabLine)

$script:UiTabKeys = @('devices', 'health', 'maint', 'report')
$script:UiTabText = @{
    devices = (T 'tab.devices')
    health  = (T 'tab.health')
    maint   = (T 'tab.maint')
    report  = (T 'tab.report')
}
$script:UiTabBtn = @{}
$script:UiTabUnder = @{}
$tabX = 12
if ($arUi) { $tabX = 12 }
$tabOrder = $script:UiTabKeys
if ($arUi) { $tabOrder = @('report', 'maint', 'health', 'devices') }
foreach ($tk in $tabOrder) {
    $tb = New-Object System.Windows.Forms.Label
    $tb.Text = $script:UiTabText[$tk]
    $tb.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $tb.ForeColor = [System.Drawing.Color]::FromArgb(75, 85, 99)
    $tb.TextAlign = 'MiddleCenter'
    $tb.AutoSize = $false
    $tb.Size = New-Object System.Drawing.Size(96, 42)
    $tb.Location = New-Object System.Drawing.Point($tabX, 0)
    $tb.Cursor = 'Hand'
    $tb.Tag = $tk
    $tabStrip.Controls.Add($tb)

    $un = New-Object System.Windows.Forms.Panel
    $un.Location = New-Object System.Drawing.Point($tabX, 41)
    $un.Size = New-Object System.Drawing.Size(96, 2)
    $un.BackColor = [System.Drawing.Color]::White
    $tabStrip.Controls.Add($un)

    $script:UiTabBtn[$tk] = $tb
    $script:UiTabUnder[$tk] = $un
    $tb.Add_Click({ param($sender, $e) try { Set-MainTab -Key ([string]$sender.Tag) } catch { } })
    $tabX = $tabX + 100
}

# ---- the body: one panel per tab, only one visible
$body = New-Object System.Windows.Forms.Panel
$body.Location = New-Object System.Drawing.Point(0, 108)
$body.Size = New-Object System.Drawing.Size(980, 556)
$body.BackColor = $uiCol.bg
$form.Controls.Add($body)

$script:UiPanels = @{}
foreach ($tk in $script:UiTabKeys) {
    $pnl = New-Object System.Windows.Forms.Panel
    $pnl.Location = New-Object System.Drawing.Point(16, 8)
    $pnl.Size = New-Object System.Drawing.Size(948, 540)
    $pnl.BackColor = $uiCol.bg
    $pnl.Visible = $false
    $body.Controls.Add($pnl)
    $script:UiPanels[$tk] = $pnl
}
$script:UiBuilt = @{}

# ---- devices: the two cards
$tabDevices = $script:UiPanels['devices']

$lblDevSummary = New-Object System.Windows.Forms.Label
$lblDevSummary.Text = (T 'dev.sumNone')
$lblDevSummary.ForeColor = [System.Drawing.Color]::FromArgb(55, 65, 81)
$lblDevSummary.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$lblDevSummary.Location = New-Object System.Drawing.Point(2, 2)
$lblDevSummary.Size = New-Object System.Drawing.Size(944, 20)
if ($arUi) { $lblDevSummary.TextAlign = 'MiddleLeft' }
$tabDevices.Controls.Add($lblDevSummary)

$grpUpdates = New-UiCard -Title (T 'grp.updates').Trim() -X 0 -Y 26 -W 948 -H 200
$tabDevices.Controls.Add($grpUpdates)

$lvUpdates = New-Object System.Windows.Forms.ListView
$lvUpdates.Location = New-Object System.Drawing.Point(16, 42)
$lvUpdates.Size = New-Object System.Drawing.Size(916, 96)
$lvUpdates.View = 'Details'
$lvUpdates.CheckBoxes = $true
$lvUpdates.FullRowSelect = $true
$lvUpdates.MultiSelect = $true
$lvUpdates.GridLines = $false
$lvUpdates.HideSelection = $false
$lvUpdates.HeaderStyle = 'Nonclickable'
$lvUpdates.BorderStyle = 'FixedSingle'
$null = $lvUpdates.Columns.Add((T 'col.tick'), 52)
$null = $lvUpdates.Columns.Add((T 'col.update'), 470)
$null = $lvUpdates.Columns.Add((T 'col.version'), 90)
$null = $lvUpdates.Columns.Add((T 'col.size'), 70)
$null = $lvUpdates.Columns.Add((T 'col.deviceOnPc'), 226)
$grpUpdates.Controls.Add($lvUpdates)
$lvUpdates.Add_HandleCreated({ try { Fit-ListColumns $lvUpdates } catch { } })
$lvUpdates.Add_Resize({ try { Fit-ListColumns $lvUpdates } catch { } })

$btnInstall = New-UiButton -Text (T 'btn.install') -X 16 -Y 148 -W 160 -H 30 -Primary
$grpUpdates.Controls.Add($btnInstall)

$btnAll = New-UiButton -Text (T 'btn.selectAll') -X 184 -Y 148 -W 110 -H 30
$btnAll.Enabled = $false
$grpUpdates.Controls.Add($btnAll)

$lblHint = New-Object System.Windows.Forms.Label
$lblHint.Text = (T 'hint.nothingInstalled')
$lblHint.ForeColor = $uiCol.muted
$lblHint.Location = New-Object System.Drawing.Point(304, 156)
$lblHint.AutoSize = $true
$grpUpdates.Controls.Add($lblHint)

$grpDevices = New-UiCard -Title (T 'grp.devices').Trim() -X 0 -Y 238 -W 948 -H 290
$tabDevices.Controls.Add($grpDevices)

$lblFilter = New-Object System.Windows.Forms.Label
$lblFilter.Text = (T 'lbl.show')
$lblFilter.ForeColor = $uiCol.muted
$lblFilter.Location = New-Object System.Drawing.Point(16, 44)
$lblFilter.AutoSize = $true
$grpDevices.Controls.Add($lblFilter)

$cmbFilter = New-Object System.Windows.Forms.ComboBox
$cmbFilter.Location = New-Object System.Drawing.Point(90, 40)
$cmbFilter.Size = New-Object System.Drawing.Size(240, 24)
$cmbFilter.DropDownStyle = 'DropDownList'
$null = $cmbFilter.Items.Add((T 'filter.all'))
$null = $cmbFilter.Items.Add((T 'filter.updates'))
$null = $cmbFilter.Items.Add((T 'filter.problems'))
$cmbFilter.SelectedIndex = 0
$grpDevices.Controls.Add($cmbFilter)

$btnFixAll = New-UiButton -Text (T 'btn.fixAll') -X 348 -Y 40 -W 150 -H 26
$grpDevices.Controls.Add($btnFixAll)

$lblDevHint = New-Object System.Windows.Forms.Label
$lblDevHint.Text = (T 'hint.rightClick')
$lblDevHint.ForeColor = $uiCol.muted
$lblDevHint.Location = New-Object System.Drawing.Point(508, 45)
$lblDevHint.Size = New-Object System.Drawing.Size(250, 18)
$lblDevHint.Visible = $true
$grpDevices.Controls.Add($lblDevHint)

# only shown when the record says there is something to undo, so it never
# crowds the row: it takes the space the right-click hint gives up
$btnUndo = New-UiButton -Text (T 'btn.undo') -X 508 -Y 40 -W 190 -H 26
$btnUndo.Visible = $false
$grpDevices.Controls.Add($btnUndo)
$btnUndo.Add_Click({
    try {
        Log-Line 'undo: pressed'
        Start-DriverUndo
    } catch {
        Show-Error 'The last driver install could not be undone.' $_
    }
})

$btnBackup = New-UiButton -Text (T 'btn.backup') -X 774 -Y 40 -W 158 -H 26
$grpDevices.Controls.Add($btnBackup)

$lvDevices = New-Object System.Windows.Forms.ListView
$lvDevices.Location = New-Object System.Drawing.Point(16, 74)
$lvDevices.Size = New-Object System.Drawing.Size(916, 220)
$lvDevices.View = 'Details'
$lvDevices.FullRowSelect = $true
$lvDevices.GridLines = $false
$lvDevices.MultiSelect = $false
$lvDevices.HideSelection = $false
$lvDevices.HeaderStyle = 'Nonclickable'
$lvDevices.BorderStyle = 'FixedSingle'
# One list, used here and again when the language changes, so the two can never
# drift apart. They did: the list was built with five columns and the language
# switch renamed six, so the switch left the header reading Device | Class |
# Status | Driver Version | Date with Provider gone.
$script:DevCols = @(
    @('col.device', 380),
    @('col.status', 200),
    @('col.drvVersion', 110),
    @('col.date', 90),
    @('col.provider', 136)
)
foreach ($dc in $script:DevCols) { $null = $lvDevices.Columns.Add((T $dc[0]), [int]$dc[1]) }
$grpDevices.Controls.Add($lvDevices)

# the empty state is a sentence in the card, not five column headers over
# nothing: a table that failed to fill looks like a fault, not an answer
$lblDevEmpty = New-Object System.Windows.Forms.Label
$lblDevEmpty.Text = ''
$lblDevEmpty.ForeColor = [System.Drawing.Color]::FromArgb(55, 65, 81)
$lblDevEmpty.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
$lblDevEmpty.Location = New-Object System.Drawing.Point(16, 78)
$lblDevEmpty.Size = New-Object System.Drawing.Size(900, 60)
$lblDevEmpty.Visible = $false
if ($arUi) { $lblDevEmpty.TextAlign = 'MiddleLeft' }
$grpDevices.Controls.Add($lblDevEmpty)

# a real button, not a sentence sending him to another tab: when the read has
# not landed, this asks again from here. It is only shown in the empty state,
# and it stays enabled while it asks, because a button that looks pressable and
# does nothing is the fault that 1.21.2 was about.
$btnDevAgain = New-UiButton -Text (T 'btn.devAgain') -X 16 -Y 146 -W 150 -H 28
$btnDevAgain.Visible = $false
if ($arUi) { $btnDevAgain.Left = (916 - 16 - 150) }
$grpDevices.Controls.Add($btnDevAgain)
$btnDevAgain.Add_Click({
    if ($script:DevAsking) { Log-Line 'devices: ask again ignored, a read is already running'; return }
    $script:DevAsking = $true
    try {
        Log-Line 'devices: ask again pressed'
        Stop-DeviceRetry
        Set-Ready (T 'dev.asking')
        try { [System.Windows.Forms.Application]::DoEvents() } catch { }
        $S['Devices'] = Get-Inventory
        Update-DeviceScreen
        $n = 0
        try { $n = [int]@($S['Devices']).Count } catch { $n = 0 }
        Log-Line ('devices: ask again answered with ' + [string]$n)
        if ($n -eq 0) { Start-DeviceRetry }
    } catch {
        Warn-Line ('ask again failed: ' + $_.Exception.Message)
        Show-Error 'Could not read the devices on this PC.' $_
    } finally {
        $script:DevAsking = $false
    }
})
$lvDevices.Add_HandleCreated({ try { Fit-ListColumns $lvDevices } catch { } })
$lvDevices.Add_Resize({ try { Fit-ListColumns $lvDevices } catch { } })
$lvDevices.Add_ItemChecked({ try { Fit-ListColumns $lvDevices } catch { } })

$menuDev = New-Object System.Windows.Forms.ContextMenuStrip
$miFix = New-Object System.Windows.Forms.ToolStripMenuItem
$miFix.Text = (T 'menu.fix')
$null = $menuDev.Items.Add($miFix)
$miPage = New-Object System.Windows.Forms.ToolStripMenuItem
$miPage.Text = (T 'menu.page')
$null = $menuDev.Items.Add($miPage)
$miCopy = New-Object System.Windows.Forms.ToolStripMenuItem
$miCopy.Text = (T 'menu.copy')
$null = $menuDev.Items.Add($miCopy)
$miUndo = New-Object System.Windows.Forms.ToolStripMenuItem
$miUndo.Text = (T 'menu.undo')
$null = $menuDev.Items.Add($miUndo)
$miInstall = New-Object System.Windows.Forms.ToolStripMenuItem
$miInstall.Text = (T 'menu.installTicked')
$null = $menuDev.Items.Add($miInstall)
$lvDevices.ContextMenuStrip = $menuDev

$miUndo.Add_Click({
    try {
        Log-Line 'undo: asked from the device menu'
        Start-DriverUndo
    } catch {
        Show-Error 'The last driver install could not be undone.' $_
    }
})

$miInstall.Add_Click({
    try {
        $ticked = 0
        foreach ($it in $lvUpdates.Items) { if ($it.Checked) { $ticked = $ticked + 1 } }
        Log-Line ('install: asked from the device menu, ' + [string]$ticked + ' ticked')
        Set-Status (T-Fmt 'install.pressed' @([string]$ticked))
        Start-Install
    } catch { Show-Error 'Install failed.' $_ }
})

if ($arUi) {
    try { $lvDevices.RightToLeft = 'Yes' } catch { }
    try { $lvUpdates.RightToLeft = 'Yes' } catch { }
}

# ---- report tab: one page, two ways to it
$tabReport = $script:UiPanels['report']
$repCard = New-UiCard -Title (T 'rep.card') -X 0 -Y 0 -W 948 -H 220
$tabReport.Controls.Add($repCard)

$lblRepLine = New-Object System.Windows.Forms.Label
$lblRepLine.Text = (T 'rep.cardLine')
$lblRepLine.ForeColor = [System.Drawing.Color]::FromArgb(55, 65, 81)
$lblRepLine.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$lblRepLine.Location = New-Object System.Drawing.Point(16, 44)
$lblRepLine.Size = New-Object System.Drawing.Size(900, 40)
$lblRepLine.TextAlign = 'TopLeft'
if ($arUi) { $lblRepLine.TextAlign = 'TopLeft' }
$repCard.Controls.Add($lblRepLine)

$lblRepPath = New-Object System.Windows.Forms.Label
$lblRepPath.Text = ''
$lblRepPath.ForeColor = $uiCol.muted
$lblRepPath.Font = New-Object System.Drawing.Font('Consolas', 8)
$lblRepPath.Location = New-Object System.Drawing.Point(16, 88)
$lblRepPath.Size = New-Object System.Drawing.Size(900, 20)
$repCard.Controls.Add($lblRepPath)

$btnReport = New-UiButton -Text (T 'rep.makeNew') -X 16 -Y 124 -W 200 -H 32 -Primary
$repCard.Controls.Add($btnReport)

$btnFolder = New-UiButton -Text (T 'rep.openFolder') -X 226 -Y 124 -W 190 -H 32
$repCard.Controls.Add($btnFolder)

$btnClose = New-UiButton -Text (T 'btn.close') -X 426 -Y 124 -W 110 -H 32
$repCard.Controls.Add($btnClose)

# ---- footer: what the program is doing, and the buttons that go with it
$footer = New-Object System.Windows.Forms.Panel
$footer.Location = New-Object System.Drawing.Point(0, 664)
$footer.Size = New-Object System.Drawing.Size(980, 56)
$footer.BackColor = [System.Drawing.Color]::White
$form.Controls.Add($footer)

$footerLine = New-Object System.Windows.Forms.Panel
$footerLine.Location = New-Object System.Drawing.Point(0, 0)
$footerLine.Size = New-Object System.Drawing.Size(980, 1)
$footerLine.BackColor = $uiCol.line
$footer.Controls.Add($footerLine)

$lblStatus = New-Object System.Windows.Forms.Label
$lblStatus.Text = ''
$lblStatus.ForeColor = [System.Drawing.Color]::FromArgb(55, 65, 81)
$lblStatus.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$lblStatus.Location = New-Object System.Drawing.Point(20, 10)
# wide enough for a full sentence at 9pt: at 420 a long one lost its tail
$lblStatus.Size = New-Object System.Drawing.Size(560, 18)
if ($arUi) { $lblStatus.TextAlign = 'MiddleLeft' }
$footer.Controls.Add($lblStatus)

$lblSummary = New-Object System.Windows.Forms.Label
$lblSummary.Text = ''
$lblSummary.ForeColor = $uiCol.muted
$lblSummary.Font = New-Object System.Drawing.Font('Segoe UI', 8.5)
$lblSummary.Location = New-Object System.Drawing.Point(20, 30)
$lblSummary.Size = New-Object System.Drawing.Size(420, 18)
if ($arUi) { $lblSummary.TextAlign = 'MiddleLeft' }
$footer.Controls.Add($lblSummary)

$bar = New-Object System.Windows.Forms.ProgressBar
$bar.Location = New-Object System.Drawing.Point(450, 20)
$bar.Size = New-Object System.Drawing.Size(110, 16)
$bar.Style = 'Marquee'
$bar.MarqueeAnimationSpeed = 25
$bar.Visible = $false
$footer.Controls.Add($bar)

$btnLog = New-UiButton -Text (T 'btn.log') -X 578 -Y 13 -W 96 -H 30 -Quiet
$footer.Controls.Add($btnLog)

$btnSettings = New-UiButton -Text (T 'btn.settings') -X 676 -Y 13 -W 96 -H 30 -Quiet
$footer.Controls.Add($btnSettings)

$btnStop = New-UiButton -Text (T 'btn.stop') -X 774 -Y 13 -W 86 -H 30
$btnStop.Enabled = $false
$footer.Controls.Add($btnStop)

$btnScan = New-UiButton -Text (T 'btn.scan') -X 862 -Y 13 -W 98 -H 30 -Primary
$footer.Controls.Add($btnScan)

# the two screens that own their own window keep those functions; the tabs open
# them inside the body so the shell stays one window
$script:UiEmbed = @{
    health = { param($pnl) Show-Health -EmbedIn $pnl }
    maint  = { param($pnl) Show-Maintenance -EmbedIn $pnl }
}
$script:UiTabIndex = 'devices'

function Set-MainTab {
    param([string]$Key)
    if (-not $Key) { return }
    if (-not $script:UiPanels.ContainsKey($Key)) { return }
    $script:UiTabIndex = $Key
    foreach ($k in $script:UiTabKeys) {
        $on = ($k -eq $Key)
        try {
            if ($on) {
                $script:UiTabBtn[$k].ForeColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
                $script:UiTabBtn[$k].Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
                $script:UiTabUnder[$k].BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
            } else {
                $script:UiTabBtn[$k].ForeColor = [System.Drawing.Color]::FromArgb(75, 85, 99)
                $script:UiTabBtn[$k].Font = New-Object System.Drawing.Font('Segoe UI', 9)
                $script:UiTabUnder[$k].BackColor = [System.Drawing.Color]::White
            }
        } catch { }
        try { $script:UiPanels[$k].Visible = $on } catch { }
    }
    # a status line from the last screen must not sit on this one
    try { $lblStatus.Text = '' } catch { }
    try { if ($Key -eq 'devices') { Update-InstallButton } } catch { }
    try {
        if ($Key -eq 'report') {
            Update-ReportTabLine
            $btnScan.BackColor = [System.Drawing.Color]::White
            $btnScan.ForeColor = [System.Drawing.Color]::FromArgb(17, 24, 39)
            $btnScan.FlatAppearance.BorderSize = 1
            $btnScan.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(215, 219, 224)
            $btnScan.Font = New-Object System.Drawing.Font('Segoe UI', 9)
        } else {
            $btnScan.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
            $btnScan.ForeColor = [System.Drawing.Color]::White
            $btnScan.FlatAppearance.BorderSize = 0
            $btnScan.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
        }
    } catch { }

    # a screen is built the first time its tab is opened, and never again unless
    # it failed; a failure shows a fallback in the tab, not a dead window
    if ($script:UiEmbed.ContainsKey($Key)) {
        if (-not $script:UiBuilt.ContainsKey($Key)) {
            $script:UiBuilt[$Key] = $true
            $pnl = $script:UiPanels[$Key]
            try {
                & $script:UiEmbed[$Key] $pnl
            } catch {
                Log-Line ('screen ' + $Key + ' could not be drawn: ' + $_.Exception.Message)
                Show-UiFallback -Panel $pnl -Key $Key
            }
            if ($pnl.Controls.Count -eq 0) {
                Log-Line ('screen ' + $Key + ' drew nothing')
                Show-UiFallback -Panel $pnl -Key $Key
            }
        }
    }
}

function Show-UiFallback {
    param($Panel, [string]$Key)
    try {
        $Panel.Controls.Clear()
        $card = New-UiCard -Title (T 'ui.failed') -X 0 -Y 0 -W 948 -H 200
        $Panel.Controls.Add($card)

        $msg = New-Object System.Windows.Forms.Label
        $msg.Text = (T 'ui.failedHint')
        $msg.ForeColor = [System.Drawing.Color]::FromArgb(55, 65, 81)
        $msg.Location = New-Object System.Drawing.Point(16, 44)
        $msg.Size = New-Object System.Drawing.Size(900, 40)
        $card.Controls.Add($msg)

        $b1 = New-UiButton -Text (T 'ui.openWindow') -X 16 -Y 96 -W 240 -H 32 -Primary
        $b1.Tag = $Key
        $b1.Add_Click({
            param($sender, $e)
            try {
                $k = [string]$sender.Tag
                if ($k -eq 'health') { Show-Health } elseif ($k -eq 'maint') { Show-Maintenance }
            } catch { Show-Error (T 'ui.failed') $_ }
        })
        $card.Controls.Add($b1)

        $b2 = New-UiButton -Text (T 'ui.retry') -X 266 -Y 96 -W 200 -H 32
        $b2.Tag = $Key
        $b2.Add_Click({
            param($sender, $e)
            try {
                $k = [string]$sender.Tag
                $script:UiBuilt.Remove($k)
                Set-MainTab -Key $k
            } catch { }
        })
        $card.Controls.Add($b2)

        $b3 = New-UiButton -Text (T 'btn.log') -X 476 -Y 96 -W 120 -H 32 -Quiet
        $b3.Add_Click({ try { if ($script:UiOpenLog) { & $script:UiOpenLog } } catch { } })
        $card.Controls.Add($b3)
    } catch { }
}

$btnSettings.Add_Click({ try { Show-Settings } catch { Show-Error (T 'ui.failed') $_ } })

$btnFolder.Add_Click({
    try {
        $dir = [string]$S['OutDir']
        if (-not $dir) { $dir = [System.IO.Path]::GetDirectoryName((Get-SelfPath)) }
        Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $dir + '"') | Out-Null
    } catch { try { On-Report } catch { } }
})

$script:UiOpenLog = { try { Show-Log } catch { } }
$script:UiBuilt['devices'] = $true
$script:UiBuilt['report'] = $true
Set-MainTab -Key 'devices'

# ------------------------------------------------------------------ ui helpers

function Set-UiDirection {
    # Which way the window reads. This has to run again every time the language
    # changes, not only when the window is built: a window still mirrored while
    # it holds English reverses every sentence at the segment level, so a count
    # that should read "61 devices" is drawn at the end of the line, "Show:"
    # becomes ":Show", and the tabs keep the order they were built in.
    param([bool]$Mirror)
    $dir = 'No'
    if ($Mirror) { $dir = 'Yes' }
    try { $form.RightToLeft = $dir } catch { }
    try { $form.RightToLeftLayout = $Mirror } catch { }
    try { $header.RightToLeft = $dir } catch { }
    try { $lvDevices.RightToLeft = $dir } catch { }
    try { $lvUpdates.RightToLeft = $dir } catch { }
    # the tabs run the other way round in Arabic, and each underline sits under
    # its own label, so both move together
    try {
        $order = @($script:UiTabKeys)
        if ($Mirror) { [array]::Reverse($order) }
        $x = 12
        foreach ($tk in $order) {
            try { $script:UiTabBtn[$tk].Left = $x } catch { }
            try { $script:UiTabUnder[$tk].Left = $x } catch { }
            $x = $x + 100
        }
    } catch { }
    try {
        if ($Mirror) { $btnDevAgain.Left = (916 - 16 - 150) } else { $btnDevAgain.Left = 16 }
    } catch { }
    try { & $mirrorHeader } catch { }
    # the column widths are fitted to the headers, and the headers just changed
    try { Fit-ListColumns $lvDevices } catch { }
    try { Fit-ListColumns $lvUpdates } catch { }
}

function Apply-Language {
    # Re-reads every visible label from the table. Called at startup and again
    # the moment the language is changed, so the two never mix.
    try { $lblSub.Text = (T 'app.subtitle') } catch { }
    try { $lblVersion.Text = (T-Fmt 'app.version' @($ScriptVersion)) } catch { }
    try { Set-UiDirection -Mirror (Test-ArabicMode) } catch { }
    try { $btnScan.Text = (T 'btn.scan') } catch { }
    try { $btnStop.Text = (T 'btn.stop') } catch { }
    try { $grpUpdates.Controls[0].Text = (T 'grp.updates').Trim() } catch { }
    try { $script:UiTabText['devices'] = (T 'tab.devices') } catch { }
    try { $script:UiTabText['health'] = (T 'tab.health') } catch { }
    try { $script:UiTabText['maint'] = (T 'tab.maint') } catch { }
    try { $script:UiTabText['report'] = (T 'tab.report') } catch { }
    try {
        foreach ($k in $script:UiTabKeys) { $script:UiTabBtn[$k].Text = [string]$script:UiTabText[$k] }
    } catch { }
    try { $lvUpdates.Columns[0].Text = (T 'col.tick') } catch { }
    try {
        $lvUpdates.Columns[1].Text = (T 'col.update')
        $lvUpdates.Columns[2].Text = (T 'col.version')
        $lvUpdates.Columns[3].Text = (T 'col.size')
        $lvUpdates.Columns[4].Text = (T 'col.deviceOnPc')
    } catch { }
    try { $btnInstall.Text = (T 'btn.install') } catch { }
    try {
        $anyUnchecked = $false
        foreach ($it in $lvUpdates.Items) { if (-not $it.Checked) { $anyUnchecked = $true; break } }
        if ($lvUpdates.Items.Count -gt 0 -and -not $anyUnchecked) { $btnAll.Text = (T 'btn.clearAll') }
        else { $btnAll.Text = (T 'btn.selectAll') }
    } catch { }
    try { $lblHint.Text = (T 'hint.nothingInstalled') } catch { }
    try { $grpDevices.Controls[0].Text = (T 'grp.devices').Trim() } catch { }
    try { $lblFilter.Text = (T 'lbl.show') } catch { }
    try {
        $idx = $cmbFilter.SelectedIndex
        $cmbFilter.Items.Clear()
        $null = $cmbFilter.Items.Add((T 'filter.all'))
        $null = $cmbFilter.Items.Add((T 'filter.updates'))
        $null = $cmbFilter.Items.Add((T 'filter.problems'))
        if ($idx -lt 0) { $idx = 0 }
        $cmbFilter.SelectedIndex = $idx
    } catch { }
    try {
        # the same list the columns were built from, and never an index past the
        # end: a caught exception here would leave half the header renamed
        for ($ci = 0; $ci -lt $script:DevCols.Count; $ci++) {
            if ($ci -lt $lvDevices.Columns.Count) { $lvDevices.Columns[$ci].Text = (T $script:DevCols[$ci][0]) }
        }
    } catch { }
    try { $btnFixAll.Text = (T 'btn.fixAll') } catch { }
    try { $lblDevHint.Text = (T 'hint.rightClick') } catch { }
    try { $miFix.Text = (T 'menu.fix') } catch { }
    try { $miPage.Text = (T 'menu.page') } catch { }
    try { $miCopy.Text = (T 'menu.copy') } catch { }
    try { $miUndo.Text = (T 'menu.undo') } catch { }
    try { $btnBackup.Text = (T 'btn.backup') } catch { }
    try { $btnUndo.Text = (T 'btn.undo') } catch { }
    try { $btnLog.Text = (T 'btn.log') } catch { }
    try { $btnReport.Text = (T 'btn.report') } catch { }
    try { $btnClose.Text = (T 'btn.close') } catch { }
    try { $btnSettings.Text = (T 'btn.settings') } catch { }
    try { $btnDownload.Text = (T 'btn.download') } catch { }

    try {
        if ($S['Devices'].Count -gt 0) { Fill-DeviceList }
    } catch { }
    try {
        if (-not $S['Busy']) {
            if ($S['Devices'].Count -gt 0) { Set-Ready (T-Fmt 'status.devicesFound' @([string]$S['Devices'].Count)) }
            else { Set-Ready (T 'status.starting') }
        }
    } catch { }
}


function New-CardBitmap {
    param([string]$Kind, [int]$Size, $Color)
    $bmp = New-Object System.Drawing.Bitmap($Size, $Size)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.Clear([System.Drawing.Color]::Transparent)
        $k = [double]$Size / 24.0
        $pen = New-Object System.Drawing.Pen($Color, [single](1.8 * $k))
        $brush = New-Object System.Drawing.SolidBrush($Color)
        $pt = { param($x, $y) New-Object System.Drawing.PointF([single]($x * $k), [single]($y * $k)) }
        if ($Kind -eq 'disk') {
            $g.DrawRectangle($pen, [single](3 * $k), [single](4 * $k), [single](18 * $k), [single](16 * $k))
            $g.DrawEllipse($pen, [single](6 * $k), [single](9 * $k), [single](5 * $k), [single](5 * $k))
            $g.DrawLine($pen, [single](13 * $k), [single](9 * $k), [single](18 * $k), [single](9 * $k))
            $g.DrawLine($pen, [single](13 * $k), [single](12 * $k), [single](18 * $k), [single](12 * $k))
            $g.DrawLine($pen, [single](13 * $k), [single](15 * $k), [single](18 * $k), [single](15 * $k))
        } elseif ($Kind -eq 'battery') {
            $g.DrawRectangle($pen, [single](2 * $k), [single](7 * $k), [single](17 * $k), [single](10 * $k))
            $g.DrawRectangle($pen, [single](19.5 * $k), [single](10 * $k), [single](2.5 * $k), [single](4 * $k))
            $g.FillRectangle($brush, [single](4.5 * $k), [single](9.5 * $k), [single](8 * $k), [single](5 * $k))
        } elseif ($Kind -eq 'memory') {
            $g.DrawRectangle($pen, [single](5 * $k), [single](8 * $k), [single](14 * $k), [single](8 * $k))
            $g.DrawLine($pen, [single](8 * $k), [single](16 * $k), [single](8 * $k), [single](19 * $k))
            $g.DrawLine($pen, [single](12 * $k), [single](16 * $k), [single](12 * $k), [single](19 * $k))
            $g.DrawLine($pen, [single](16 * $k), [single](16 * $k), [single](16 * $k), [single](19 * $k))
            $g.DrawLine($pen, [single](9 * $k), [single](5 * $k), [single](9 * $k), [single](8 * $k))
            $g.DrawLine($pen, [single](15 * $k), [single](5 * $k), [single](15 * $k), [single](8 * $k))
        } elseif ($Kind -eq 'freeze') {
            $g.DrawLine($pen, [single](12 * $k), [single](3 * $k), [single](12 * $k), [single](21 * $k))
            $g.DrawLine($pen, [single](4.5 * $k), [single](7.5 * $k), [single](19.5 * $k), [single](16.5 * $k))
            $g.DrawLine($pen, [single](19.5 * $k), [single](7.5 * $k), [single](4.5 * $k), [single](16.5 * $k))
        } elseif ($Kind -eq 'error') {
            $tri = New-Object 'System.Drawing.PointF[]' 3
            $tri[0] = (& $pt 12 3.5)
            $tri[1] = (& $pt 21.5 20)
            $tri[2] = (& $pt 2.5 20)
            $g.DrawPolygon($pen, $tri)
            $g.DrawLine($pen, [single](12 * $k), [single](10 * $k), [single](12 * $k), [single](14.5 * $k))
            $g.FillEllipse($brush, [single](11.2 * $k), [single](16.2 * $k), [single](1.8 * $k), [single](1.8 * $k))
        } else {
            $g.DrawEllipse($pen, [single](8.8 * $k), [single](8.8 * $k), [single](6.4 * $k), [single](6.4 * $k))
            $g.DrawLine($pen, [single](12 * $k), [single](2.5 * $k), [single](12 * $k), [single](6 * $k))
            $g.DrawLine($pen, [single](12 * $k), [single](18 * $k), [single](12 * $k), [single](21.5 * $k))
            $g.DrawLine($pen, [single](2.5 * $k), [single](12 * $k), [single](6 * $k), [single](12 * $k))
            $g.DrawLine($pen, [single](18 * $k), [single](12 * $k), [single](21.5 * $k), [single](12 * $k))
            $g.DrawLine($pen, [single](5.2 * $k), [single](5.2 * $k), [single](7.7 * $k), [single](7.7 * $k))
            $g.DrawLine($pen, [single](16.3 * $k), [single](16.3 * $k), [single](18.8 * $k), [single](18.8 * $k))
            $g.DrawLine($pen, [single](18.8 * $k), [single](5.2 * $k), [single](16.3 * $k), [single](7.7 * $k))
            $g.DrawLine($pen, [single](7.7 * $k), [single](16.3 * $k), [single](5.2 * $k), [single](18.8 * $k))
        }
        $pen.Dispose()
        $brush.Dispose()
    } catch { } finally {
        try { $g.Dispose() } catch { }
    }
    return $bmp
}

function Show-Health {
    param([System.Windows.Forms.Control]$EmbedIn = $null)
    if ($S['Busy']) {
        if ($script:RenderMode) {
            Log-Line 'render: the health screen was asked for while the program thought it was busy'
        } else {
            try { [System.Windows.Forms.MessageBox]::Show((T 'dlg.stillWorking'), 'PC Care', 'OK', 'Information') | Out-Null } catch { }
            return
        }
    }
    $ar = Test-ArabicMode
    $hf = New-Object System.Windows.Forms.Form
    $hf.Text = (T 'diag.title')
    $hf.ClientSize = New-Object System.Drawing.Size(880, 690)
    $hf.StartPosition = 'CenterParent'
    $hf.MinimizeBox = $false
    $hf.ShowInTaskbar = $false
    $hf.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $hf.BackColor = [System.Drawing.Color]::FromArgb(244, 246, 248)
    if ($ar) { $hf.RightToLeft = 'Yes' }

    # Controls built at runtime are not scaled by WinForms, so every pixel
    # literal below goes through this. At 96 dpi it multiplies by 1.
    $dpiScale = 1.0
    try { if ([int]$hf.DeviceDpi -gt 0) { $dpiScale = [double]$hf.DeviceDpi / 96.0 } } catch { $dpiScale = 1.0 }
    if ($dpiScale -lt 1) { $dpiScale = 1 }
    $px = { param($v) return [int][math]::Round([double]$v * $dpiScale) }

    $fBig = New-Object System.Drawing.Font('Segoe UI', 16, [System.Drawing.FontStyle]::Bold)
    $fVal = New-Object System.Drawing.Font('Segoe UI', 15, [System.Drawing.FontStyle]::Bold)
    $fUnit = New-Object System.Drawing.Font('Segoe UI', 9)
    $fCap = New-Object System.Drawing.Font('Segoe UI', 8.5)
    $fTitle = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
    $fBody = New-Object System.Drawing.Font('Segoe UI', 9)
    $fMono = New-Object System.Drawing.Font('Consolas', 8.5)
    $fDetail = $fMono
    if ($ar) { $fDetail = New-Object System.Drawing.Font('Segoe UI', 8.5) }

    $hUi = @{
        cards = New-Object System.Collections.ArrayList
        stack = $null
        banner = $null
        footer = $null
        width = 832
        check = $null
        checkBtn = $null
        checkNote = $null
    }

    # a two row table: the cards take everything, the buttons keep their strip
    $hRoot = New-Object System.Windows.Forms.TableLayoutPanel
    $hRoot.Dock = 'Fill'
    $hRoot.ColumnCount = 1
    $hRoot.RowCount = 2
$null = $hRoot.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100)))
$null = $hRoot.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
$null = $hRoot.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, (& $px 58))))
    $hf.Controls.Add($hRoot)

    $hStack = New-Object System.Windows.Forms.Panel
    $hStack.Dock = 'Fill'
    $hStack.AutoScroll = $true
    $hStack.BackColor = [System.Drawing.Color]::FromArgb(244, 246, 248)
    $hStack.Padding = New-Object System.Windows.Forms.Padding(0)
    $hRoot.Controls.Add($hStack, 0, 0)
    $hUi.stack = $hStack
    $script:HealthStack = $hStack

    $hFooter = New-Object System.Windows.Forms.FlowLayoutPanel
    $hFooter.Dock = 'Fill'
    $hFooter.FlowDirection = 'RightToLeft'
    $hFooter.WrapContents = $false
    $hFooter.BackColor = [System.Drawing.Color]::White
    $hFooter.Padding = New-Object System.Windows.Forms.Padding(10, 12, 10, 10)
    $hRoot.Controls.Add($hFooter, 0, 1)

    $hRun = New-Object System.Windows.Forms.Button
    $hRun.Text = (T 'diag.run')
    $hRun.Size = New-Object System.Drawing.Size(150, 32)
    $hRun.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
    $hRun.ForeColor = [System.Drawing.Color]::White
    $hRun.FlatStyle = 'Flat'
    $hRun.FlatAppearance.BorderSize = 0
    $hFooter.Controls.Add($hRun)

    $hAdmin = New-Object System.Windows.Forms.Button
    $hAdmin.Text = (T 'admin.button')
    $hAdmin.Size = New-Object System.Drawing.Size(190, 32)
    $hFooter.Controls.Add($hAdmin)
    if (Test-Admin) { $hAdmin.Visible = $false }

    $hReport = New-Object System.Windows.Forms.Button
    $hReport.Text = (T 'btn.report')
    $hReport.Size = New-Object System.Drawing.Size(130, 32)
    $hFooter.Controls.Add($hReport)

    # the diagnostic record, for when we need it from him. It is not on the
    # face of any card: it goes to the clipboard, and to the log.
    $hCopy = New-Object System.Windows.Forms.Button
    $hCopy.Text = (T 'cd.techCopy')
    $hCopy.Size = New-Object System.Drawing.Size(200, 32)
    $hFooter.Controls.Add($hCopy)

    $hClose = New-Object System.Windows.Forms.Button
    $hClose.Text = (T 'btn.close')
    $hClose.Size = New-Object System.Drawing.Size(100, 32)
    $hFooter.Controls.Add($hClose)

    # one place that lays the cards out from the top, used after every change
    $hRelayout = {
        # reserve the vertical scrollbar, or the cards are wider than the client
        # area as soon as it appears, which is what put a horizontal bar there
        $sbW = 0
        try { $sbW = [System.Windows.Forms.SystemInformation]::VerticalScrollBarWidth } catch { $sbW = 0 }
        $w = $hStack.ClientSize.Width - $sbW
        if ($w -lt 320) { $w = $hStack.ClientSize.Width }
        if ($w -lt 200) { $w = 560 }
        $cardW = $w - (& $px 28)
        $hUi.width = $cardW
        $y = (& $px 14)
        if ($null -ne $hUi.banner) {
            $hUi.banner.Location = New-Object System.Drawing.Point((& $px 14), $y)
            $hUi.banner.Size = New-Object System.Drawing.Size($cardW, (& $px 92))
            $y = $y + (& $px 92) + (& $px 12)
        }
        foreach ($c in $hUi.cards) {
            $h = 70
            try { $h = $c.GetPreferredSize((New-Object System.Drawing.Size($cardW, 0))).Height } catch { $h = 70 }
            if ($h -lt 70) { $h = 70 }
            $c.Location = New-Object System.Drawing.Point((& $px 14), $y)
            $c.Size = New-Object System.Drawing.Size($cardW, $h)
            $y = $y + $h + (& $px 12)
        }
        $hStack.AutoScrollMinSize = New-Object System.Drawing.Size(0, ($y + (& $px 10)))
    }

    # builds one card: icon + title + chip, big numbers, lines, folded details
    $hMakeCard = {
        param($Card)
        $cardW = $hUi.width
        $inner = $cardW - (& $px 28)
        $tbl = New-Object System.Windows.Forms.TableLayoutPanel
        $tbl.ColumnCount = 1
        $tbl.RowCount = 0
        $tbl.AutoSize = $false
        $tbl.Width = $cardW
        $tbl.Padding = New-Object System.Windows.Forms.Padding((& $px 14), (& $px 12), (& $px 14), (& $px 12))
        $tbl.BackColor = [System.Drawing.Color]::White
        $tbl.Margin = New-Object System.Windows.Forms.Padding(0)

        $head = New-Object System.Windows.Forms.TableLayoutPanel
        $head.ColumnCount = 3
        $head.RowCount = 1
$null = $head.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, (& $px 34))))
$null = $head.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100)))
$null = $head.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::AutoSize)))
$null = $head.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, (& $px 30))))
        $head.Height = (& $px 30)
        $head.Margin = New-Object System.Windows.Forms.Padding(0)

        $pic = New-Object System.Windows.Forms.PictureBox
        $pic.Size = New-Object System.Drawing.Size((& $px 26), (& $px 26))
        $pic.SizeMode = 'CenterImage'
        $pic.Margin = New-Object System.Windows.Forms.Padding(0, 1, 0, 0)
        $col = [System.Drawing.Color]::FromArgb(65, 80, 107)
        if ([string]$Card.level -eq 'bad') { $col = [System.Drawing.Color]::FromArgb(179, 38, 30) }
        if ([string]$Card.level -eq 'warn') { $col = [System.Drawing.Color]::FromArgb(160, 105, 0) }
        try { $pic.Image = New-CardBitmap -Kind ([string]$Card.icon) -Size (& $px 24) -Color $col } catch { }
        $head.Controls.Add($pic, 0, 0)

        $lt = New-Object System.Windows.Forms.Label
        $lt.Text = [string]$Card.title
        $lt.Font = $fTitle
        $lt.AutoSize = $false
        $lt.Dock = 'Fill'
        $lt.TextAlign = 'MiddleLeft'
        if ($ar) { $lt.TextAlign = 'MiddleLeft' }
        $lt.Margin = New-Object System.Windows.Forms.Padding((& $px 4), 0, (& $px 10), 0)
        $head.Controls.Add($lt, 1, 0)

        $chip = New-Object System.Windows.Forms.Label
        $chip.Text = '  ' + [string]$Card.chip + '  '
        $chip.Font = $fCap
        $chip.AutoSize = $true
        $chip.Dock = 'None'
        $chip.TextAlign = 'MiddleCenter'
        $chip.Margin = New-Object System.Windows.Forms.Padding(0, (& $px 2), 0, (& $px 2))
        $chip.Padding = New-Object System.Windows.Forms.Padding((& $px 8), (& $px 3), (& $px 8), (& $px 3))
        if ([string]$Card.level -eq 'ok') { $chip.BackColor = [System.Drawing.Color]::FromArgb(230, 244, 234); $chip.ForeColor = [System.Drawing.Color]::FromArgb(15, 123, 62) }
        elseif ([string]$Card.level -eq 'warn') { $chip.BackColor = [System.Drawing.Color]::FromArgb(254, 243, 199); $chip.ForeColor = [System.Drawing.Color]::FromArgb(138, 90, 0) }
        elseif ([string]$Card.level -eq 'bad') { $chip.BackColor = [System.Drawing.Color]::FromArgb(252, 232, 230); $chip.ForeColor = [System.Drawing.Color]::FromArgb(179, 38, 30) }
        else { $chip.BackColor = [System.Drawing.Color]::FromArgb(238, 241, 245); $chip.ForeColor = [System.Drawing.Color]::FromArgb(68, 80, 107) }
        $head.Controls.Add($chip, 2, 0)

        $tbl.RowCount = 1
$null = $tbl.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::AutoSize)))
        $head.Dock = 'Top'
        $tbl.Controls.Add($head, 0, 0)

        $metrics = @($Card.metrics)
        if ($metrics.Count -gt 0) {
            $row = New-Object System.Windows.Forms.FlowLayoutPanel
            $row.FlowDirection = 'LeftToRight'
            $row.WrapContents = $true
            $row.AutoSize = $true
            $row.Dock = 'Top'
            $row.MaximumSize = New-Object System.Drawing.Size($inner, 0)
            $row.Margin = New-Object System.Windows.Forms.Padding(0, (& $px 8), 0, (& $px 2))
            $row.Width = $inner
            foreach ($mt in $metrics) {
                $box = New-Object System.Windows.Forms.Panel
                $box.Size = New-Object System.Drawing.Size((& $px 126), (& $px 78))
                $box.Margin = New-Object System.Windows.Forms.Padding(0, 0, (& $px 6), (& $px 6))

                $top = New-Object System.Windows.Forms.FlowLayoutPanel
                $top.FlowDirection = 'LeftToRight'
                $top.WrapContents = $false
                $top.AutoSize = $true
                $top.AutoSizeMode = 'GrowAndShrink'
                $top.Dock = 'Top'
                $top.Height = (& $px 36)
                $top.Margin = New-Object System.Windows.Forms.Padding(0)

                $lv = New-Object System.Windows.Forms.Label
                $lv.Text = [string]$mt.value
                $lv.Font = $fVal
                $lv.AutoSize = $true
                $lv.Margin = New-Object System.Windows.Forms.Padding(0)
                $top.Controls.Add($lv)

                if ([string]$mt.unit) {
                    $lu = New-Object System.Windows.Forms.Label
                    $lu.Text = [string]$mt.unit
                    $lu.Font = $fUnit
                    $lu.ForeColor = [System.Drawing.Color]::FromArgb(110, 120, 135)
                    $lu.AutoSize = $true
                    $lu.Margin = New-Object System.Windows.Forms.Padding((& $px 3), (& $px 16), 0, 0)
                    $top.Controls.Add($lu)
                }
                $box.Controls.Add($top)

                $lc = New-Object System.Windows.Forms.Label
                $lc.Text = [string]$mt.label
                $lc.Font = $fCap
                $lc.ForeColor = [System.Drawing.Color]::FromArgb(102, 112, 133)
                $lc.AutoSize = $false
                $lc.Size = New-Object System.Drawing.Size((& $px 126), (& $px 18))
                $lc.TextAlign = 'MiddleLeft'
                if ($ar) { $lc.TextAlign = 'MiddleLeft' }
                $lc.Location = New-Object System.Drawing.Point(0, (& $px 36))
                $box.Controls.Add($lc)

                if ([double]$mt.pct -ge 0) {
                    $track = New-Object System.Windows.Forms.Panel
                    $track.Size = New-Object System.Drawing.Size((& $px 110), (& $px 6))
                    $mx = 0
                    if ($ar) { $mx = (& $px 126) - (& $px 110) - (& $px 8) }
                    $track.Location = New-Object System.Drawing.Point($mx, (& $px 60))
                    $track.BackColor = [System.Drawing.Color]::FromArgb(238, 241, 245)
                    $fillW = [int]([math]::Round((& $px 110) * ([double]$mt.pct / 100.0)))
                    if ($fillW -gt (& $px 110)) { $fillW = (& $px 110) }
                    if ($fillW -lt 1) { $fillW = 1 }
                    $fill = New-Object System.Windows.Forms.Panel
                    $fill.Size = New-Object System.Drawing.Size($fillW, (& $px 6))
                    $fill.Location = New-Object System.Drawing.Point(0, 0)
                    $fill.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
                    if ([string]$mt.level -eq 'warn') { $fill.BackColor = [System.Drawing.Color]::FromArgb(183, 121, 31) }
                    if ([string]$mt.level -eq 'bad') { $fill.BackColor = [System.Drawing.Color]::FromArgb(179, 38, 30) }
                    $track.Controls.Add($fill)
                    $box.Controls.Add($track)
                }
                $row.Controls.Add($box)
            }
            $tbl.RowCount = $tbl.RowCount + 1
$null = $tbl.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::AutoSize)))
            $tbl.Controls.Add($row, 0, $tbl.RowCount - 1)
        }

        foreach ($ln in @($Card.lines)) {
            if (-not [string]$ln) { continue }
            $lb = New-Object System.Windows.Forms.Label
            $lb.Text = [string]$ln
            $lb.Font = $fBody
            $lb.ForeColor = [System.Drawing.Color]::FromArgb(71, 84, 103)
            $lb.AutoSize = $true
            $lb.Dock = 'Top'
            $lb.MaximumSize = New-Object System.Drawing.Size($inner, 0)
            $lb.Margin = New-Object System.Windows.Forms.Padding(0, (& $px 6), 0, 0)
            $tbl.RowCount = $tbl.RowCount + 1
$null = $tbl.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::AutoSize)))
            $tbl.Controls.Add($lb, 0, $tbl.RowCount - 1)
        }

        $details = @($Card.details)
        $cardGroups = $null
        try { $cardGroups = $Card['groups'] } catch { $cardGroups = $null }
        $hasGroups = ($null -ne $cardGroups -and @($cardGroups).Count -gt 0)
        if ($hasGroups -or $details.Count -gt 0) {
            # grouped facts get a two column table, the value on the right, so a
            # row reads the same in the window and in the report
            $dl = $null
            if ($hasGroups) {
                try {
                    $grid = New-Object System.Windows.Forms.TableLayoutPanel
                    $grid.ColumnCount = 2
                    $grid.AutoSize = $true
                    $grid.AutoSizeMode = 'GrowAndShrink'
                    $grid.Dock = 'Top'
                    $grid.MaximumSize = New-Object System.Drawing.Size($inner, 0)
                    $grid.Width = $inner
                    $grid.Margin = New-Object System.Windows.Forms.Padding(0, (& $px 8), 0, 0)
                    $null = $grid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 46)))
                    $null = $grid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 54)))

                    foreach ($g in @($cardGroups)) {
                        if ($null -eq $g) { continue }
                        $gt = ''
                        try { $gt = [string]$g['title'] } catch { $gt = '' }
                        if (-not $gt) { continue }
                        $gh = New-Object System.Windows.Forms.Label
                        $gh.Text = $gt
                        $gh.Font = New-Object System.Drawing.Font('Segoe UI', 8.5, [System.Drawing.FontStyle]::Bold)
                        $gh.ForeColor = [System.Drawing.Color]::FromArgb(52, 64, 84)
                        $gh.AutoSize = $true
                        $gh.Margin = New-Object System.Windows.Forms.Padding(0, (& $px 8), 0, (& $px 2))
                        $grid.RowCount = $grid.RowCount + 1
                        $null = $grid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::AutoSize)))
                        $grid.Controls.Add($gh, 0, $grid.RowCount - 1)
                        $grid.SetColumnSpan($gh, 2)

                        foreach ($r in @($g['rows'])) {
                            if ($null -eq $r) { continue }
                            $lk = New-Object System.Windows.Forms.Label
                            $lk.Text = [string]$r['label']
                            $lk.Font = $fCap
                            $lk.ForeColor = [System.Drawing.Color]::FromArgb(102, 112, 133)
                            $lk.AutoSize = $true
                            $lk.Margin = New-Object System.Windows.Forms.Padding(0, (& $px 3), (& $px 10), (& $px 3))
                            $lv2 = New-Object System.Windows.Forms.Label
                            $lv2.Text = [string]$r['value']
                            $lv2.Font = $fCap
                            $lv2.ForeColor = [System.Drawing.Color]::FromArgb(16, 24, 40)
                            $lv2.AutoSize = $true
                            $lv2.MaximumSize = New-Object System.Drawing.Size([int]($inner * 0.54), 0)
                            $lv2.Margin = New-Object System.Windows.Forms.Padding(0, (& $px 3), 0, (& $px 3))
                            $grid.RowCount = $grid.RowCount + 1
                            $null = $grid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::AutoSize)))
                            $grid.Controls.Add($lk, 0, $grid.RowCount - 1)
                            $grid.Controls.Add($lv2, 1, $grid.RowCount - 1)
                        }
                    }

                    # the groups are drawn as rows here, so the flattened copy
                    # of the same rows would print every fact a second time
                    if ($details.Count -gt 0 -and -not $hasGroups) {
                        $tail = New-Object System.Windows.Forms.Label
                        $tail.Text = ($details -join "`r`n")
                        $tail.Font = $fDetail
                        $tail.ForeColor = [System.Drawing.Color]::FromArgb(90, 100, 115)
                        $tail.AutoSize = $true
                        $tail.Margin = New-Object System.Windows.Forms.Padding(0, (& $px 8), 0, 0)
                        $grid.RowCount = $grid.RowCount + 1
                        $null = $grid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::AutoSize)))
                        $grid.Controls.Add($tail, 0, $grid.RowCount - 1)
                        $grid.SetColumnSpan($tail, 2)
                    }
                    $dl = $grid
                } catch {
                    Log-Line ('grouped details could not be drawn: ' + $_.Exception.Message)
                    $dl = $null
                }
            }
            if ($null -eq $dl) {
                $dl = New-Object System.Windows.Forms.Label
                $dl.Text = ($details -join "`r`n")
                $dl.Font = $fDetail
                $dl.ForeColor = [System.Drawing.Color]::FromArgb(90, 100, 115)
                $dl.AutoSize = $true
                $dl.Dock = 'Top'
                $dl.MaximumSize = New-Object System.Drawing.Size($inner, 0)
                $dl.Margin = New-Object System.Windows.Forms.Padding(0, (& $px 8), 0, 0)
            }
            $dl.Visible = $true

            $tg = New-Object System.Windows.Forms.LinkLabel
            $tg.Text = (T 'vd.hide')
            $tg.Font = $fBody
            $tg.AutoSize = $true
            $tg.Dock = 'Top'
            $tg.LinkColor = [System.Drawing.Color]::FromArgb(26, 86, 219)
            $tg.Margin = New-Object System.Windows.Forms.Padding(0, (& $px 10), 0, 0)
            # the label travels on the link itself: a scriptblock cannot see the
            # builder's locals once it has returned, which is why this did nothing
            $tg.Tag = $dl
            $tg.Add_Click({
                try {
                    $target = $this.Tag
                    if ($null -ne $target) {
                        $target.Visible = -not $target.Visible
                        $this.Text = (T 'vd.details')
                        if ($target.Visible) { $this.Text = (T 'vd.hide') }
                        if ($null -ne $target.Parent) { $target.Parent.PerformLayout() }
                    }
                } catch { }
            })

            $tbl.RowCount = $tbl.RowCount + 1
$null = $tbl.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::AutoSize)))
            $tbl.Controls.Add($tg, 0, $tbl.RowCount - 1)
            $tbl.RowCount = $tbl.RowCount + 1
$null = $tbl.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::AutoSize)))
            $tbl.Controls.Add($dl, 0, $tbl.RowCount - 1)
        }

        # the card's own action, where the card is
        $actList = @()
        try { $actList = @($Card['actions']) } catch { $actList = @() }
        $pendingNote = $null
        if ($actList.Count -eq 0) {
            $one = $null
            try { $one = $Card['action'] } catch { $one = $null }
            if ($null -ne $one) { $actList = @($one) }
        }
        foreach ($act in $actList) {
        if ($null -ne $act) {
            $rowA = New-Object System.Windows.Forms.FlowLayoutPanel
            $rowA.FlowDirection = 'LeftToRight'
            $rowA.WrapContents = $false
            $rowA.AutoSize = $true
            $rowA.Dock = 'Top'
            $rowA.Margin = New-Object System.Windows.Forms.Padding(0, (& $px 10), 0, (& $px 2))

            $ab = New-Object System.Windows.Forms.Button
            $ab.Text = [string]$act['label']
            $ab.AutoSize = $false
            $ab.Size = New-Object System.Drawing.Size((& $px 172), (& $px 32))
            $ab.FlatStyle = 'Flat'
            $ab.FlatAppearance.BorderSize = 1
            $ab.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
            $ab.BackColor = [System.Drawing.Color]::White
            $ab.ForeColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
            $ab.Font = $fBody
            $ab.Cursor = 'Hand'
            $ab.Margin = New-Object System.Windows.Forms.Padding(0)
            $ab.Tag = [string]$act['key']
            if ([string]$act['why']) {
                $tip = New-Object System.Windows.Forms.ToolTip
                $tip.SetToolTip($ab, [string]$act['why'])
            }
            # the check button answers on the card itself, so it is wired to the
            # screen it sits on; everything else leaves for its own window
            if ([string]$act['key'] -eq 'checkupdate') {
                $ab.Add_MouseDown({
                    try { Log-Line ('update check: mouse down on the check button, enabled=' + [string]$this.Enabled) } catch { }
                })
                $ab.Add_Click({
                    try {
                        Log-Line 'update check: the button was pressed on the This PC card'
                        $cb = $null
                        try { $cb = $hUi.check } catch { $cb = $null }
                        if ($null -ne $cb) { & $cb } else {
                            $res = Invoke-UpdateCheckNow
                            try { [System.Windows.Forms.MessageBox]::Show([string]$res['line'], (T 'upd.checkTitle'), 'OK', 'Information') | Out-Null } catch { }
                        }
                    } catch {
                        try { Log-Line ('update check: the press ended in an error: ' + [string]$_.Exception.Message) } catch { }
                    }
                })
                $note = New-Object System.Windows.Forms.Label
                $note.Text = ''
                try { $note.Text = [string]$S['CheckLine'] } catch { $note.Text = '' }
                $note.AutoSize = $true
                $note.Font = $fBody
                $note.ForeColor = [System.Drawing.Color]::FromArgb(71, 85, 105)
                try {
                    if ([string]$S['CheckState'] -eq 'newer') { $note.ForeColor = [System.Drawing.Color]::FromArgb(37, 99, 235) }
                    if ([string]$S['CheckState'] -eq 'failed') { $note.ForeColor = [System.Drawing.Color]::FromArgb(179, 38, 30) }
                } catch { }
                $note.Margin = New-Object System.Windows.Forms.Padding(0, (& $px 8), 0, 0)
                $note.MaximumSize = New-Object System.Drawing.Size($inner, 0)
                $note.Dock = 'Top'
                if (-not [string]$note.Text) { $note.Visible = $false }
                $pendingNote = $note
                $hUi.checkBtn = $ab
                $hUi.checkNote = $note
            } else {
                $ab.Add_Click({
                    try { Invoke-HealthAction -Key ([string]$this.Tag) -Owner ($this.FindForm()) } catch { }
                })
            }
            $rowA.Controls.Add($ab)
            $tbl.RowCount = $tbl.RowCount + 1
$null = $tbl.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::AutoSize)))
            $tbl.Controls.Add($rowA, 0, $tbl.RowCount - 1)
            if ($null -ne $pendingNote) {
                # the answer to a press sits under the row of buttons, across the
                # whole card, so a long sentence wraps instead of being cut off
                $tbl.RowCount = $tbl.RowCount + 1
$null = $tbl.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::AutoSize)))
                $tbl.Controls.Add($pendingNote, 0, $tbl.RowCount - 1)
                $pendingNote = $null
            }
        }
        }

        return $tbl
    }

    # draws the whole window from the model
    $hRender = {
        param($Model)
        $hStack.SuspendLayout()
        try {
            $hStack.Controls.Clear()
            $hUi.cards = New-Object System.Collections.ArrayList
            $hUi.banner = $null
            $sbW = 0
            try { $sbW = [System.Windows.Forms.SystemInformation]::VerticalScrollBarWidth } catch { $sbW = 0 }
            $cardW = $hStack.ClientSize.Width - $sbW - (& $px 28)
            if ($cardW -lt (& $px 260)) { $cardW = $hStack.ClientSize.Width - (& $px 20) }
            if ($cardW -lt (& $px 200)) { $cardW = (& $px 560) }
            $hUi.width = $cardW

            $lvl = 'none'
            $bt = (T 'diag.working')
            # an empty pane says nothing; this says what is happening while the
            # numbers are still being read
            $bs = (T 'diag.workingWhy')
            if ($null -ne $Model) {
                $lvl = [string]$Model.level
                $bt = [string]$Model.title
                $bs = [string]$Model.subtitle
            }

            $bn = New-Object System.Windows.Forms.Panel
            # tall enough for an Arabic heading and the line under it, which are
            # both taller than their Latin twins
            $bn.Size = New-Object System.Drawing.Size($cardW, (& $px 92))
            $bn.Location = New-Object System.Drawing.Point((& $px 14), (& $px 14))
            $bn.BackColor = [System.Drawing.Color]::FromArgb(238, 241, 245)
            $bn.ForeColor = [System.Drawing.Color]::FromArgb(40, 48, 63)
            if ($lvl -eq 'ok') { $bn.BackColor = [System.Drawing.Color]::FromArgb(232, 245, 236); $bn.ForeColor = [System.Drawing.Color]::FromArgb(11, 81, 50) }
            if ($lvl -eq 'warn') { $bn.BackColor = [System.Drawing.Color]::FromArgb(254, 246, 224); $bn.ForeColor = [System.Drawing.Color]::FromArgb(107, 74, 0) }
            if ($lvl -eq 'bad') { $bn.BackColor = [System.Drawing.Color]::FromArgb(253, 236, 234); $bn.ForeColor = [System.Drawing.Color]::FromArgb(122, 29, 23) }

            $bt1 = New-Object System.Windows.Forms.Label
            $bt1.Text = $bt
            $bt1.Font = $fBig
            $bt1.AutoSize = $false
            $bt1.Size = New-Object System.Drawing.Size(($cardW - (& $px 36)), (& $px 34))
            $bt1.TextAlign = 'MiddleLeft'
            if ($ar) { $bt1.TextAlign = 'MiddleLeft' }
            $bt1.Location = New-Object System.Drawing.Point((& $px 18), (& $px 12))
            $bn.Controls.Add($bt1)

            $bt2 = New-Object System.Windows.Forms.Label
            $bt2.Text = $bs
            $bt2.Font = $fBody
            $bt2.AutoSize = $false
            $bt2.Size = New-Object System.Drawing.Size(($cardW - (& $px 36)), (& $px 24))
            $bt2.TextAlign = 'MiddleLeft'
            if ($ar) { $bt2.TextAlign = 'MiddleLeft' }
            $bt2.Location = New-Object System.Drawing.Point((& $px 18), (& $px 54))
            $bn.Controls.Add($bt2)

            $hStack.Controls.Add($bn)
            $hUi.banner = $bn

            if ($null -ne $Model) {
                foreach ($card in @($Model.cards)) {
                    $p = & $hMakeCard $card
                    $hStack.Controls.Add($p)
                    $null = $hUi.cards.Add($p)
                }
                try { if ([bool]$Model.elevated) { $hAdmin.Visible = $false } } catch { }
            }
            & $hRelayout
        } catch {
            # the whole failure goes to the log, because this is the one place that
            # can only be diagnosed from a machine that is not this one
            $err = $_
            try {
                $type = ''
                $msg = ''
                $stack = ''
                try { $type = [string]$err.Exception.GetType().FullName } catch { $type = 'unknown type' }
                try { $msg = [string]$err.Exception.Message } catch { $msg = '' }
                try { $stack = [string]$err.ScriptStackTrace } catch { $stack = '' }
                Log-Line ('health cards could not be drawn: ' + $type + ': ' + $msg)
                if ($err.Exception.InnerException) {
                    Log-Line ('health cards inner: ' + [string]$err.Exception.InnerException.GetType().FullName + ': ' + [string]$err.Exception.InnerException.Message)
                }
                Log-Line ('health cards at: ' + ($stack -replace "`r?`n", ' | '))
                Log-Line ('health cards host: PowerShell ' + [string]$PSVersionTable.PSVersion + ', .NET ' + [string][System.Environment]::Version)
            } catch { }
            try { & $hPlain (T 'diag.cardsFailed') } catch { }
        } finally {
            $hStack.ResumeLayout($true)
        }
    }

    # The plain list: the same data, used when the cards cannot be drawn.
    $hPlain = {
        param([string]$Notice)
        $hStack.SuspendLayout()
        try {
            $hStack.Controls.Clear()
            $hUi.cards = New-Object System.Collections.ArrayList
            $hUi.banner = $null
            $tb = New-Object System.Windows.Forms.TextBox
            $tb.Multiline = $true
            $tb.ReadOnly = $true
            $tb.ScrollBars = 'Vertical'
            $tb.WordWrap = $false
            $tb.Font = $fMono
            $tb.Dock = 'Fill'
            $tb.BackColor = [System.Drawing.Color]::White
            if ($ar) { $tb.RightToLeft = 'Yes' }
            $lines = New-Object System.Collections.ArrayList
            if ($Notice) { $null = $lines.Add($Notice); $null = $lines.Add('') }
            $body = @()
            try { $body = Format-HealthText $S['Health'] $S['Freezes'] } catch { $body = @() }
            if ($null -eq $S['Health']) { $body = @((T 'diag.failed')) }
            foreach ($ln in $body) { $null = $lines.Add([string]$ln) }
            $tb.Text = ($lines -join "`r`n")
            $hStack.Controls.Add($tb)
            try {
                if ($null -ne $S['Health'] -and [bool]$S['Health'].elevated) { $hAdmin.Visible = $false }
            } catch { }
        } catch { } finally {
            $hStack.ResumeLayout($true)
        }
    }

    # One place that reads the worker's answer and draws it, used by both runs.
    $hApply = {
        param([string]$OutPath)
        $data = $null
        if ($OutPath -and (Test-Path -LiteralPath $OutPath)) {
            $raw = ''
            try { $raw = [System.IO.File]::ReadAllText($OutPath) } catch { $raw = '' }
            if ($raw) { try { $data = ($raw | ConvertFrom-Json) } catch { $data = $null } }
            try { Remove-Item -LiteralPath $OutPath -Force -ErrorAction SilentlyContinue } catch { }
        }
        $S['Health'] = $null
        $S['Freezes'] = $null
        if ($null -ne $data) {
            try { if ($data.health) { $S['Health'] = $data.health } } catch { }
            try { if ($data.freezes) { $S['Freezes'] = $data.freezes } } catch { }
        }
        if ($null -eq $S['Freezes'] -and $null -ne $S['Health']) {
            try { if ($S['Health'].freezes) { $S['Freezes'] = $S['Health'].freezes } } catch { }
        }
        $model = $null
        try { Update-CheckSnapshot -H $S['Health'] -F $S['Freezes'] -M $S['Maintenance'] } catch { }
        try { $model = Get-HealthModel -H $S['Health'] -F $S['Freezes'] -M $S['Maintenance'] } catch { $model = $null }
        & $hRender $model
        if ($null -eq $model) { Show-Notice (T 'diag.failed') 'PC Care' 'Warning' }
    }

    $hRunCheck = {
        param([switch]$Auto)
        # A form that is not top-level does not always raise Shown, so the first
        # check is started by whoever builds the screen as well as by Shown.
        # This flag is what keeps that from running twice.
        if ($Auto) {
            if ($script:HealthStarted) { return }
            $script:HealthStarted = $true
        }
        & $hRender $null
        try { [System.Windows.Forms.Application]::DoEvents() } catch { }
        try {
            $out = Join-Path $env:TEMP ('drivertool-health-' + [guid]::NewGuid().ToString('N') + '.json')
            $ok = Start-WorkerProcess -Task 'Health' -OutPath $out -PicksPath ''
            if (-not $ok) {
                Show-Notice (T 'diag.failed') 'PC Care' 'Warning'
                return
            }
            $proc = $S['WorkerProc']
            if ($null -ne $proc) { try { $null = $proc.WaitForExit(120000) } catch { } }
            $deadline = (Get-Date).AddSeconds(150)
            while ((Get-Date) -lt $deadline) {
                if (Test-Path -LiteralPath $out) { break }
                try { [System.Windows.Forms.Application]::DoEvents() } catch { }
                Start-Sleep -Milliseconds 200
            }
            & $hApply $out
            Log-Line 'health check: finished'
        } catch {
            Log-Line ('health check failed: ' + $_.Exception.Message)
            Show-Notice ((T 'diag.failed') + "`r`n`r`n" + [string]$_.Exception.Message) 'PC Care' 'Warning'
        }
    }

    $hCheckUpdate = {
        # The press leaves its receipt first, then the button says in words that
        # it is working, and it always ends in a sentence: on the card, in the
        # status line, in the log, and in a box he cannot miss.
        $btn = $null
        try { $btn = $hUi.checkBtn } catch { $btn = $null }
        $note = $null
        try { $note = $hUi.checkNote } catch { $note = $null }
        if ($null -ne $note) { try { $note.Visible = $true } catch { } }

        $busy = $false
        try { $busy = [bool]$S['CheckBusy'] } catch { $busy = $false }
        if ($busy) {
            Log-Line 'update check: a press arrived while a check was already running, so it was not started again'
            if ($null -ne $note) { try { $note.Text = (T 'upd.checkBusy') } catch { } }
            return
        }

        $S['CheckBusy'] = $true
        $wasEnabled = $true
        try {
            if ($null -ne $btn) {
                $wasEnabled = [bool]$btn.Enabled
                $btn.Text = (T 'upd.checking')
                $btn.Enabled = $false
            }
        } catch { }
        if ($null -ne $note) { try { $note.Text = (T 'upd.checkingLine') } catch { } }
        try { & $hRelayout } catch { }
        try { [System.Windows.Forms.Application]::DoEvents() } catch { }

        try {
            $prog = @{ last = -1 }
            $onWait = {
                param($secs)
                try {
                    if ($secs -lt 3) { return }
                    if ($secs -eq $prog.last) { return }
                    $prog.last = $secs
                    if ($null -ne $note) { $note.Text = (T-Fmt 'upd.checkingLong' @([string]$secs)) }
                } catch { }
            }
            $res = Invoke-UpdateCheckNow -OnWait $onWait
            $line = ''
            try { $line = [string]$res['line'] } catch { $line = '' }
            if (-not $line) { $line = (T-Fmt 'upd.checkFailed' @((T 'upd.badAnswer'))) }
            $state = ''
            try { $state = [string]$res['state'] } catch { $state = 'failed' }
            if (-not $state) { $state = 'failed' }

            try { $S['CheckLine'] = $line; $S['CheckState'] = $state } catch { }
            if ($null -ne $note) {
                try {
                    $note.Text = $line
                    $col = [System.Drawing.Color]::FromArgb(71, 85, 105)
                    if ($state -eq 'newer') { $col = [System.Drawing.Color]::FromArgb(37, 99, 235) }
                    if ($state -eq 'failed') { $col = [System.Drawing.Color]::FromArgb(179, 38, 30) }
                    $note.ForeColor = $col
                    if ($null -ne $note.Parent) { $note.Parent.PerformLayout() }
                } catch { }
                try { & $hRelayout } catch { }
            }
            try { Set-Status $line } catch { }
            $icon = 'Information'
            if ($state -eq 'failed') { $icon = 'Warning' }
            try { [System.Windows.Forms.MessageBox]::Show($line, (T 'upd.checkTitle'), 'OK', $icon) | Out-Null } catch { }
        } catch {
            $m = ''
            try { $m = [string]$_.Exception.Message } catch { $m = '' }
            Log-Line ('update check: the press ended in an error: ' + $m)
            $line = (T-Fmt 'upd.checkFailed' @($m))
            try { $S['CheckLine'] = $line; $S['CheckState'] = 'failed' } catch { }
            if ($null -ne $note) { try { $note.Text = $line; $note.Visible = $true } catch { } }
            try { & $hRelayout } catch { }
            try { [System.Windows.Forms.MessageBox]::Show($line, (T 'upd.checkTitle'), 'OK', 'Warning') | Out-Null } catch { }
        } finally {
            if ($null -ne $btn) { try { $btn.Text = (T 'act.checkupdate'); $btn.Enabled = $wasEnabled } catch { } }
            $S['CheckBusy'] = $false
        }
    }
    $hUi.check = $hCheckUpdate

    $hRunElevated = {
        & $hRender $null
        try { [System.Windows.Forms.Application]::DoEvents() } catch { }
        try {
            $out = Join-Path $env:TEMP ('drivertool-health-' + [guid]::NewGuid().ToString('N') + '.json')
            $ok = Start-WorkerProcess -Task 'Health' -OutPath $out -PicksPath '' -Elevated
            if (-not $ok) {
                $null = [System.Windows.Forms.MessageBox]::Show((T 'admin.refused'), 'PC Care', 'OK', 'Information')
                Log-Line 'health check: the administrator prompt was refused'
                return
            }
            $deadline = (Get-Date).AddSeconds(180)
            while ((Get-Date) -lt $deadline) {
                if (Test-Path -LiteralPath $out) { break }
                try { [System.Windows.Forms.Application]::DoEvents() } catch { }
                Start-Sleep -Milliseconds 250
            }
            & $hApply $out
            Log-Line 'health check: finished (elevated)'
        } catch {
            Log-Line ('health check elevated failed: ' + $_.Exception.Message)
            try { $null = [System.Windows.Forms.MessageBox]::Show((T 'admin.failed') + "`r`n`r`n" + [string]$_.Exception.Message, 'PC Care', 'OK', 'Warning') } catch { }
        }
    }

    $hRun.Add_Click({ try { & $hRunCheck } catch { } })
    $hf.Add_FormClosed({ try { $script:HealthStarted = $false } catch { } })
    $hAdmin.Add_Click({ try { & $hRunElevated } catch { } })
    $hCopy.Add_Click({
        try {
            $lines = New-Object System.Collections.ArrayList
            $model = $null
            try { $model = Get-HealthModel -H $S['Health'] -F $S['Freezes'] -M $S['Maintenance'] } catch { $model = $null }
            if ($null -ne $model) {
                foreach ($card in @($model.cards)) {
                    $tech = $null
                    try { $tech = $card.technical } catch { $tech = $null }
                    if ($null -eq $tech -or @($tech).Count -eq 0) { continue }
                    $null = $lines.Add('== ' + [string]$card.title)
                    foreach ($one in @($tech)) { $null = $lines.Add([string]$one) }
                }
            }
            if ($lines.Count -eq 0) { $null = $lines.Add((T 'ui.noTech')) }
            $text = (@($lines) -join "`r`n")
            [System.Windows.Forms.Clipboard]::SetText($text)
            Log-Line ('technical details copied: ' + (@($lines).Count) + ' line(s)')
            Set-Status (T 'cd.techCopied')
        } catch {
            Log-Line ('the technical details could not be copied: ' + [string]$_.Exception.Message)
        }
    })
    $hReport.Add_Click({
        try {
            $path = Write-Reports -State $S -OutDir $S['OutDir'] -Stamp $S['Stamp'] -OpenReport
            if ($path) { Set-Status (T-Fmt 'status.report' @($path)) }
        } catch { }
    })
    $hClose.Add_Click({ try { $hf.Close() } catch { } })
    $hStack.Add_Resize({ try { & $hRelayout } catch { } })

    $hf.Add_Shown({ try { & $hRunCheck -Auto } catch { } })

    if ($null -ne $EmbedIn) {
        # drawn inside the shell: same screen, no second window
        try {
            $hf.TopLevel = $false
            $hf.FormBorderStyle = 'None'
            $hf.StartPosition = 'Manual'
            $hf.ShowInTaskbar = $false
            $hf.Dock = 'Fill'
            $hf.Add_FormClosed({
                try { $EmbedIn.Controls.Clear() } catch { }
                try { $script:UiBuilt.Remove('health') } catch { }
                try { Set-MainTab -Key 'devices' } catch { }
            })
            # one report entry point: the tab. the button here would be a second
            try { $hReport.Visible = $false } catch { }
            $EmbedIn.Controls.Add($hf)
            $hf.Show()
            # and here, in the open: a screen with nothing in it says nothing
            try { & $hRunCheck -Auto } catch { Log-Line ('health check could not start: ' + [string]$_.Exception.Message) }
            return
        } catch {
            Log-Line ('health screen could not be drawn inside the window: ' + $_.Exception.Message)
            try { $hf.Dispose() } catch { }
            throw
        }
    }

    try { $null = $hf.ShowDialog($form) } catch { }
    try { $hf.Dispose() } catch { }
}


function Fit-ListColumns {
    # A list laid out right to left puts its last column at the left edge, and
    # if the columns are wider than the list, that column is cut off and its
    # header is unreadable. The last column takes whatever is left instead.
    param($List)
    if ($null -eq $List) { return }
    $count = 0
    try { $count = [int]$List.Columns.Count } catch { return }
    if ($count -lt 2) { return }
    $w = 0
    try { $w = [int]$List.ClientSize.Width } catch { $w = 0 }
    if ($w -lt 120) { return }
    $sum = 0
    for ($i = 0; $i -lt ($count - 1); $i++) {
        $sum = $sum + [int]$List.Columns[$i].Width
    }
    $last = $w - $sum - 4
    if ($last -lt 70) { $last = 70 }
    try { $List.Columns[$count - 1].Width = $last } catch { }
}

function New-SectionHeading {
    # A group box draws its caption on the frame line, and Arabic letters are
    # tall enough that they sit on the line itself. So the caption is empty and
    # the heading is our own label, inside the box, with room above it.
    param([string]$Text, [int]$X = 14, [int]$Y = 3, [int]$W = 660)
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $Text
    $l.Location = New-Object System.Drawing.Point($X, $Y)
    $l.Size = New-Object System.Drawing.Size($W, 15)
    $l.Font = New-Object System.Drawing.Font('Segoe UI', 8.5, [System.Drawing.FontStyle]::Bold)
    $l.ForeColor = [System.Drawing.Color]::FromArgb(17, 24, 39)
    $l.TextAlign = 'MiddleLeft'
    if (Test-ArabicMode) { $l.TextAlign = 'MiddleLeft' }
    return $l
}

function Show-Maintenance {
    param([switch]$PresetTemp, [System.Windows.Forms.Control]$EmbedIn = $null)
    $presetTemp = [bool]$PresetTemp
    if ($S['Busy']) {
        if ($script:RenderMode) {
            Log-Line 'render: the maintenance screen was asked for while the program thought it was busy'
        } else {
            try { [System.Windows.Forms.MessageBox]::Show((T 'dlg.stillWorking'), 'PC Care', 'OK', 'Information') | Out-Null } catch { }
            return
        }
    }
    $mf = New-Object System.Windows.Forms.Form
    $mf.Text = (T 'mnt.title')
    $mf.ClientSize = New-Object System.Drawing.Size(720, 690)
    $mf.StartPosition = 'CenterParent'
    $mf.MinimizeBox = $false
    $mf.ShowInTaskbar = $false
    $mf.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $mf.BackColor = [System.Drawing.Color]::FromArgb(244, 246, 248)
    if (Test-ArabicMode) { $mf.RightToLeft = 'Yes' }

    $gFiles = New-Object System.Windows.Forms.GroupBox
    $gFiles.Text = ''
    $gFiles.Location = New-Object System.Drawing.Point(14, 12)
    $gFiles.Size = New-Object System.Drawing.Size(692, 116)
    $gFiles.Controls.Add((New-SectionHeading (T 'mnt.files')))
    $mf.Controls.Add($gFiles)

    $lFilesNote = New-Object System.Windows.Forms.Label
    $lFilesNote.Text = (T 'mnt.filesNote')
    $lFilesNote.Location = New-Object System.Drawing.Point(14, 20)
    $lFilesNote.Size = New-Object System.Drawing.Size(660, 34)
    $lFilesNote.ForeColor = [System.Drawing.Color]::FromArgb(71, 85, 105)
    $gFiles.Controls.Add($lFilesNote)

    $chkDisk = New-Object System.Windows.Forms.CheckBox
    $chkDisk.Text = (T 'mnt.scanDisk')
    $chkDisk.Location = New-Object System.Drawing.Point(14, 58)
    $chkDisk.AutoSize = $true
    $gFiles.Controls.Add($chkDisk)

    $bRepair = New-Object System.Windows.Forms.Button
    $bRepair.Text = (T 'mnt.repair')
    $bRepair.Location = New-Object System.Drawing.Point(14, 80)
    $bRepair.Size = New-Object System.Drawing.Size(170, 28)
    $bRepair.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
    $bRepair.ForeColor = [System.Drawing.Color]::White
    $bRepair.FlatStyle = 'Flat'
    $bRepair.FlatAppearance.BorderSize = 0
    $gFiles.Controls.Add($bRepair)

    $gTemp = New-Object System.Windows.Forms.GroupBox
    $gTemp.Text = ''
    $gTemp.Location = New-Object System.Drawing.Point(14, 136)
    $gTemp.Size = New-Object System.Drawing.Size(692, 250)
    $gTemp.Controls.Add((New-SectionHeading (T 'mnt.temp')))
    $mf.Controls.Add($gTemp)

    $lTempNote = New-Object System.Windows.Forms.Label
    $lTempNote.Text = (T 'mnt.tempNote')
    $lTempNote.Location = New-Object System.Drawing.Point(14, 20)
    $lTempNote.Size = New-Object System.Drawing.Size(660, 34)
    $lTempNote.ForeColor = [System.Drawing.Color]::FromArgb(71, 85, 105)
    $gTemp.Controls.Add($lTempNote)

    $lstTemp = New-Object System.Windows.Forms.CheckedListBox
    $lstTemp.Location = New-Object System.Drawing.Point(14, 58)
    $lstTemp.Size = New-Object System.Drawing.Size(660, 140)
    $lstTemp.CheckOnClick = $true
    $gTemp.Controls.Add($lstTemp)

    $bScanTemp = New-Object System.Windows.Forms.Button
    $bScanTemp.Text = (T 'mnt.scanTemp')
    $bScanTemp.Location = New-Object System.Drawing.Point(14, 206)
    $bScanTemp.Size = New-Object System.Drawing.Size(170, 28)
    $gTemp.Controls.Add($bScanTemp)

    $bClean = New-Object System.Windows.Forms.Button
    $bClean.Text = (T 'mnt.clean')
    $bClean.Location = New-Object System.Drawing.Point(192, 206)
    $bClean.Size = New-Object System.Drawing.Size(190, 28)
    $bClean.Enabled = $false
    $gTemp.Controls.Add($bClean)

    $gWu = New-Object System.Windows.Forms.GroupBox
    $gWu.Text = ''
    $gWu.Location = New-Object System.Drawing.Point(14, 394)
    $gWu.Size = New-Object System.Drawing.Size(692, 132)
    $gWu.Controls.Add((New-SectionHeading (T 'wu.title')))
    $mf.Controls.Add($gWu)

    $lWuNote = New-Object System.Windows.Forms.Label
    $lWuNote.Text = (T 'wu.note')
    $lWuNote.Location = New-Object System.Drawing.Point(14, 22)
    $lWuNote.Size = New-Object System.Drawing.Size(660, 32)
    $lWuNote.ForeColor = [System.Drawing.Color]::FromArgb(71, 85, 105)
    $gWu.Controls.Add($lWuNote)

    $lWuStatus = New-Object System.Windows.Forms.Label
    $lWuStatus.Text = ''
    $lWuStatus.Location = New-Object System.Drawing.Point(14, 56)
    $lWuStatus.Size = New-Object System.Drawing.Size(660, 20)
    $lWuStatus.Font = New-Object System.Drawing.Font('Segoe UI', 8.5)
    $lWuStatus.ForeColor = [System.Drawing.Color]::FromArgb(52, 64, 84)
    try {
        $wuModel = Get-WuHealth
        $lWuStatus.Text = (Get-WuHealthText $wuModel)
    } catch {
        $lWuStatus.Text = (T 'wu.status.none')
    }
    $gWu.Controls.Add($lWuStatus)

    $bWuRepair = New-Object System.Windows.Forms.Button
    $bWuRepair.Text = (T 'wu.repair')
    $bWuRepair.Location = New-Object System.Drawing.Point(14, 80)
    $bWuRepair.Size = New-Object System.Drawing.Size(190, 28)
    $gWu.Controls.Add($bWuRepair)

    $bWuUndo = New-Object System.Windows.Forms.Button
    $bWuUndo.Text = (T 'wu.undo')
    $bWuUndo.Location = New-Object System.Drawing.Point(212, 80)
    $bWuUndo.Size = New-Object System.Drawing.Size(150, 28)
    $gWu.Controls.Add($bWuUndo)

    $lWuNote2 = New-Object System.Windows.Forms.Label
    $lWuNote2.Text = (T 'wu.registryNote')
    $lWuNote2.Location = New-Object System.Drawing.Point(374, 80)
    $lWuNote2.Size = New-Object System.Drawing.Size(300, 40)
    $lWuNote2.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
    $gWu.Controls.Add($lWuNote2)

    $lStatus = New-Object System.Windows.Forms.Label
    $lStatus.Text = ''
    $lStatus.Location = New-Object System.Drawing.Point(14, 528)
    $lStatus.Size = New-Object System.Drawing.Size(692, 20)
    $mf.Controls.Add($lStatus)

    $mLog = New-Object System.Windows.Forms.TextBox
    $mLog.Multiline = $true
    $mLog.ReadOnly = $true
    $mLog.ScrollBars = 'Vertical'
    $mLog.WordWrap = $false
    $mLog.Location = New-Object System.Drawing.Point(14, 550)
    $mLog.Size = New-Object System.Drawing.Size(692, 92)
    $mLog.BackColor = [System.Drawing.Color]::White
    $mLog.Font = New-Object System.Drawing.Font('Consolas', 8)
    $mf.Controls.Add($mLog)

    $bClose = New-Object System.Windows.Forms.Button
    $bClose.Text = (T 'btn.close')
    $bClose.Location = New-Object System.Drawing.Point(606, 650)
    $bClose.Size = New-Object System.Drawing.Size(100, 30)
    $mf.Controls.Add($bClose)

    $script:MaintStop = $false

    # wait for a worker, showing its log as it grows
    $waitFor = {
        param([string]$OutPath, [string]$LogPath, [int]$Seconds)

        $deadline = (Get-Date).AddSeconds($Seconds)
        $shown = 0
        while ((Get-Date) -lt $deadline) {
            if (Test-Path -LiteralPath $OutPath) { break }
            if ($script:MaintStop) { break }
            if ($LogPath -and (Test-Path -LiteralPath $LogPath)) {
                try {
                    $all = @(Get-Content -LiteralPath $LogPath -ErrorAction SilentlyContinue)
                    if ($all.Count -gt $shown) {
                        $new = $all[$shown..($all.Count - 1)]
                        $shown = $all.Count
                        $mLog.AppendText((($new -join "`r`n") + "`r`n"))
                        $mLog.SelectionStart = $mLog.TextLength
                        $mLog.ScrollToCaret()
                    }
                } catch { }
            }
            try { [System.Windows.Forms.Application]::DoEvents() } catch { }
            Start-Sleep -Milliseconds 400
        }
        try { [System.Windows.Forms.Application]::DoEvents() } catch { }
    }

    $readPayload = {
        param([string]$OutPath)
        $data = $null
        try {
            if ($OutPath -and (Test-Path -LiteralPath $OutPath)) {
                $raw = [System.IO.File]::ReadAllText($OutPath)
                if ($raw) { $data = ($raw | ConvertFrom-Json) }
            }
        } catch { $data = $null }
        return $data
    }

    # ---- system files
    $bRepair.Add_Click({
        try {
            $ask = (T 'mnt.confirmRepair')
            $ans = 'No'
            try { $ans = ([System.Windows.Forms.MessageBox]::Show($ask, (T 'mnt.files'), 'YesNo', 'Question', 'No')).ToString() } catch { $ans = 'No' }
            if ($ans -ne 'Yes') { return }

            $script:MaintStop = $false
            $mLog.Text = ''
            $lStatus.Text = (T 'mnt.running')
            $bRepair.Enabled = $false
            $bScanTemp.Enabled = $false
            $bClean.Enabled = $false

            $pick = Join-Path $env:TEMP ('drivertool-repair-' + [guid]::NewGuid().ToString('N') + '.json')
            $obj = @{ scanDisk = [bool]$chkDisk.Checked }
            [System.IO.File]::WriteAllText($pick, ($obj | ConvertTo-Json), (New-Object System.Text.UTF8Encoding($false)))

            $out = Join-Path $env:TEMP ('drivertool-repair-' + [guid]::NewGuid().ToString('N') + '.json')
            $log = $out + '.log'
            Log-Line ('maintenance: repair started, disk scan=' + [string]$chkDisk.Checked)
            if (-not (Confirm-RestorePointBeforeRepair -Why 'before the maintenance repair')) {
                $lStatus.Text = (T 'rp.declined')
                $bRepair.Enabled = $true
                $bScanTemp.Enabled = $true
                $bClean.Enabled = $true
                return
            }
            $ok = Start-WorkerProcess -Task 'Repair' -OutPath $out -PicksPath $pick -Elevated
            if (-not $ok) {
                $lStatus.Text = (T 'mnt.refused')
                $bRepair.Enabled = $true
                $bScanTemp.Enabled = $true
                return
            }
            & $waitFor $out $log 3600
            $data = (& $readPayload $out)
            if ($null -eq $data) {
                $lStatus.Text = (T 'mnt.cantStart')
            } else {
                $mm = $S['Maintenance']
                if ($null -eq $mm) { $mm = @{} }
                $mm['repair'] = $data
                $S['Maintenance'] = $mm
                $lines = New-Object System.Collections.ArrayList
                foreach ($st in @($data.steps)) {
                    $null = $lines.Add(([string]$st.id).ToUpper() + ': ' + (T 'mnt.colCode') + ' ' + [string]$st.code + ' - ' + [string]$st.meaning + ' (' + [string]$st.seconds + 's)')
                }
                $mLog.Text = ($lines -join "`r`n")
                $lStatus.Text = (T 'mnt.done')
                Log-Line ('maintenance: repair finished, ok=' + [string]$data.ok)
            }
            foreach ($f in @($pick, $out, $log)) { try { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue } } catch { } }
            $bRepair.Enabled = $true
            $bScanTemp.Enabled = $true
            $bClean.Enabled = ($lstTemp.Items.Count -gt 0)
        } catch {
            $lStatus.Text = (T 'mnt.cantStart')
            $bRepair.Enabled = $true
            $bScanTemp.Enabled = $true
        }
    })

    # ---- temporary files
    $bScanTemp.Add_Click({
        try {
            $lStatus.Text = (T 'mnt.running')
            $mLog.Text = ''
            $bScanTemp.Enabled = $false
            $bClean.Enabled = $false
            $lstTemp.Items.Clear()

            $out = Join-Path $env:TEMP ('drivertool-clean-' + [guid]::NewGuid().ToString('N') + '.json')
            $ok = Start-WorkerProcess -Task 'CleanupScan' -OutPath $out -PicksPath ''
            if (-not $ok) { $lStatus.Text = (T 'mnt.cantStart'); $bScanTemp.Enabled = $true; return }
            & $waitFor $out '' 180
            $data = (& $readPayload $out)
            if ($null -ne $data) {
                $idx = 0
                foreach ($it in @($data.items)) {
                    $sizeText = (Get-SizeText ([int64]$it.bytes))
                    $base = [string]$it.label
                    $lk = Get-CleanupLabelKey ([string]$it.id)
                    if ($lk) { $base = (T $lk) }
                    $label = $base + '   (' + (T-Fmt 'mnt.sizeOf' @([string]$it.files, $sizeText)) + ')'
                    if (-not [bool]$it.exists) { $label = $base + '   (' + (T 'mnt.none') + ')' }
                    $null = $lstTemp.Items.Add($label)
                    if ([bool]$it.exists -and [bool]$it.on) { $lstTemp.SetItemChecked($idx, $true) }
                    $idx = $idx + 1
                }
                if ($presetTemp) {
                    for ($q = 0; $q -lt $lstTemp.Items.Count; $q++) { try { $lstTemp.SetItemChecked($q, $true) } catch { } }
                }
                $S['CleanupScan'] = $data
            }
            $lStatus.Text = (T 'mnt.done')
            try { if (Test-Path -LiteralPath $out) { Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue } } catch { }
            $bScanTemp.Enabled = $true
            $bClean.Enabled = ($lstTemp.Items.Count -gt 0)
        } catch {
            $lStatus.Text = (T 'mnt.cantStart')
            $bScanTemp.Enabled = $true
        }
    })

    $bClean.Add_Click({
        try {
            $scan = $S['CleanupScan']
            if ($null -eq $scan) { return }
            $items = @($scan.items)
            $ids = New-Object System.Collections.ArrayList
            $listText = ''
            $bytes = [int64]0
            for ($i = 0; $i -lt $items.Count; $i++) {
                if ($lstTemp.GetItemChecked($i)) {
                    $null = $ids.Add([string]$items[$i].id)
                    $listText = $listText + '   - ' + [string]$items[$i].label + '  (' + (Get-SizeText ([int64]$items[$i].bytes)) + ')' + "`r`n"
                    $bytes = $bytes + [int64]$items[$i].bytes
                }
            }
            if ($ids.Count -eq 0) {
                try { [System.Windows.Forms.MessageBox]::Show((T 'mnt.nothingTicked'), 'PC Care', 'OK', 'Information') | Out-Null } catch { }
                return
            }
            $ask = (T-Fmt 'mnt.confirmClean' @((Get-SizeText $bytes), [string]$ids.Count, $listText))
            $ans = 'No'
            try { $ans = ([System.Windows.Forms.MessageBox]::Show($ask, (T 'mnt.temp'), 'YesNo', 'Warning', 'No')).ToString() } catch { $ans = 'No' }
            if ($ans -ne 'Yes') { return }

            $lStatus.Text = (T 'mnt.running')
            $mLog.Text = ''
            $bClean.Enabled = $false
            $bRepair.Enabled = $false

            $pick = Join-Path $env:TEMP ('drivertool-clean-' + [guid]::NewGuid().ToString('N') + '.json')
            [System.IO.File]::WriteAllText($pick, (@{ ids = @($ids) } | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
            $out = Join-Path $env:TEMP ('drivertool-cleanrun-' + [guid]::NewGuid().ToString('N') + '.json')
            Log-Line ('maintenance: cleanup started for ' + [string]$ids.Count + ' place(s)')
            $ok = Start-WorkerProcess -Task 'CleanupRun' -OutPath $out -PicksPath $pick -Elevated
            if (-not $ok) { $lStatus.Text = (T 'mnt.refused'); $bClean.Enabled = $true; $bRepair.Enabled = $true; return }
            & $waitFor $out '' 600
            $data = (& $readPayload $out)
            if ($null -ne $data) {
                $mm = $S['Maintenance']
                if ($null -eq $mm) { $mm = @{} }
                $mm['cleanup'] = $data
                $S['Maintenance'] = $mm
                $lStatus.Text = (T-Fmt 'mnt.freedLine' @([string]$data.files, (Get-SizeText ([int64]$data.freed)), [string]$data.skipped))
                Log-Line ('maintenance: cleanup removed ' + [string]$data.files + ' file(s), ' + [string](Get-SizeText ([int64]$data.freed)))
                $bScanTemp.PerformClick()
            } else {
                $lStatus.Text = (T 'mnt.cantStart')
            }
            foreach ($f in @($pick, $out)) { try { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue } } catch { } }
            $bRepair.Enabled = $true
        } catch {
            $lStatus.Text = (T 'mnt.cantStart')
            $bClean.Enabled = $true
            $bRepair.Enabled = $true
        }
    })


    # ---- Windows Update repair
    $bWuRepair.Add_Click({
        try {
            $ans = 'No'
            try { $ans = ([System.Windows.Forms.MessageBox]::Show((T 'wu.confirm'), (T 'wu.title'), 'YesNo', 'Question', 'No')).ToString() } catch { $ans = 'No' }
            if ($ans -ne 'Yes') { return }

            $script:MaintStop = $false
            $mLog.Text = ''
            $lStatus.Text = (T 'mnt.running')
            $bWuRepair.Enabled = $false
            $bWuUndo.Enabled = $false

            $pick = Join-Path $env:TEMP ('drivertool-wu-' + [guid]::NewGuid().ToString('N') + '.json')
            [System.IO.File]::WriteAllText($pick, (@{ action = 'repair' } | ConvertTo-Json), (New-Object System.Text.UTF8Encoding($false)))
            $out = Join-Path $env:TEMP ('drivertool-wu-' + [guid]::NewGuid().ToString('N') + '.json')
            Log-Line 'maintenance: Windows Update repair started'
            if (-not (Confirm-RestorePointBeforeRepair -Why 'before the Windows Update repair')) {
                $lStatus.Text = (T 'rp.declined')
                $bWuRepair.Enabled = $true
                $bWuUndo.Enabled = $true
                return
            }
            $ok = Start-WorkerProcess -Task 'WuRepair' -OutPath $out -PicksPath $pick -Elevated
            if (-not $ok) { $lStatus.Text = (T 'mnt.refused'); $bWuRepair.Enabled = $true; $bWuUndo.Enabled = $true; return }
            & $waitFor $out '' 600
            $data = (& $readPayload $out)
            if ($null -eq $data) {
                $lStatus.Text = (T 'mnt.cantStart')
            } else {
                $mm = $S['Maintenance']
                if ($null -eq $mm) { $mm = @{} }
                $mm['wu'] = $data
                $S['Maintenance'] = $mm
                $lines = New-Object System.Collections.ArrayList
                foreach ($sv in @($data.services)) {
                    if ([string]$sv.phase -eq 'before') { $null = $lines.Add((T-Fmt 'wu.service' @([string]$sv.name, [string]$sv.state))) }
                }
                foreach ($fd in @($data.folders)) {
                    if ([bool]$fd.ok) { $null = $lines.Add((T-Fmt 'wu.folder' @([string]$fd.path, [string]$fd.target))) }
                    elseif ([string]$fd.error -eq 'missing') { $null = $lines.Add((T-Fmt 'wu.folderMissing' @([string]$fd.path))) }
                    else { $null = $lines.Add([string]$fd.path + ': ' + [string]$fd.error) }
                }
                foreach ($sv in @($data.services)) {
                    if ([string]$sv.phase -eq 'after') { $null = $lines.Add((T-Fmt 'wu.service' @([string]$sv.name, [string]$sv.state))) }
                }
                if ([bool]$data.ok) { $lStatus.Text = (T 'wu.done') } else { $lStatus.Text = (T 'wu.failed') }
                $mLog.Text = ($lines -join "`r`n")
                Log-Line ('maintenance: Windows Update repair finished, ok=' + [string]$data.ok)
            }
            foreach ($f in @($pick, $out)) { try { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue } } catch { } }
            $bWuRepair.Enabled = $true
            $bWuUndo.Enabled = $true
        } catch {
            $lStatus.Text = (T 'mnt.cantStart')
            $bWuRepair.Enabled = $true
            $bWuUndo.Enabled = $true
        }
    })

    $bWuUndo.Add_Click({
        try {
            $ans = 'No'
            try { $ans = ([System.Windows.Forms.MessageBox]::Show((T 'wu.confirmUndo'), (T 'wu.title'), 'YesNo', 'Question', 'No')).ToString() } catch { $ans = 'No' }
            if ($ans -ne 'Yes') { return }

            $mLog.Text = ''
            $lStatus.Text = (T 'mnt.running')
            $bWuRepair.Enabled = $false
            $bWuUndo.Enabled = $false

            $pick = Join-Path $env:TEMP ('drivertool-wu-' + [guid]::NewGuid().ToString('N') + '.json')
            [System.IO.File]::WriteAllText($pick, (@{ action = 'undo' } | ConvertTo-Json), (New-Object System.Text.UTF8Encoding($false)))
            $out = Join-Path $env:TEMP ('drivertool-wu-' + [guid]::NewGuid().ToString('N') + '.json')
            Log-Line 'maintenance: Windows Update folders put back'
            $ok = Start-WorkerProcess -Task 'WuRepair' -OutPath $out -PicksPath $pick -Elevated
            if (-not $ok) { $lStatus.Text = (T 'mnt.refused'); $bWuRepair.Enabled = $true; $bWuUndo.Enabled = $true; return }
            & $waitFor $out '' 300
            $data = (& $readPayload $out)
            $lines = New-Object System.Collections.ArrayList
            $any = $false
            if ($null -ne $data) {
                foreach ($fd in @($data.folders)) {
                    if ([bool]$fd.restored) { $any = $true; $null = $lines.Add([string]$fd.from + ' -> ' + [string]$fd.path) }
                    elseif ([string]$fd.error) { $null = $lines.Add([string]$fd.path + ': ' + [string]$fd.error) }
                }
            }
            if ($any) { $lStatus.Text = (T 'wu.undoDone') } else { $lStatus.Text = (T 'wu.undoNone') }
            $mLog.Text = ($lines -join "`r`n")
            foreach ($f in @($pick, $out)) { try { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue } } catch { } }
            $bWuRepair.Enabled = $true
            $bWuUndo.Enabled = $true
        } catch {
            $lStatus.Text = (T 'mnt.cantStart')
            $bWuRepair.Enabled = $true
            $bWuUndo.Enabled = $true
        }
    })

    if ($presetTemp) {
        $mf.Add_Shown({ try { $bScanTemp.PerformClick() } catch { } })
    }

    $bClose.Add_Click({ try { $script:MaintStop = $true; $mf.Close() } catch { } })

    $mf.Add_FormClosing({ try { $script:MaintStop = $true } catch { } })

    if ($null -ne $EmbedIn) {
        try {
            $mf.TopLevel = $false
            $mf.FormBorderStyle = 'None'
            $mf.StartPosition = 'Manual'
            $mf.ShowInTaskbar = $false
            $mf.Dock = 'Fill'
            $mf.AutoScroll = $true
            $mf.Add_FormClosed({
                try { $EmbedIn.Controls.Clear() } catch { }
                try { $script:UiBuilt.Remove('maint') } catch { }
                try { Set-MainTab -Key 'devices' } catch { }
            })
            $EmbedIn.Controls.Add($mf)
            $mf.Show()
            return
        } catch {
            Log-Line ('maintenance screen could not be drawn inside the window: ' + $_.Exception.Message)
            try { $mf.Dispose() } catch { }
            throw
        }
    }

    try { $null = $mf.ShowDialog($form) } catch { }
    try { $mf.Dispose() } catch { }
}

function Invoke-HealthAction {
    param([string]$Key, $Owner)
    if (-not $Key) { return }
    if ($Key -eq 'checkupdate') {
        # the card wires this button to its own screen; this is the road in when
        # it could not, and it still has to end in words
        $res = $null
        try { $res = Invoke-UpdateCheckNow } catch { $res = $null }
        $line = ''
        if ($null -ne $res) { try { $line = [string]$res['line'] } catch { $line = '' } }
        if (-not $line) { $line = (T-Fmt 'upd.checkFailed' @((T 'upd.badAnswer'))) }
        try { [System.Windows.Forms.MessageBox]::Show($line, (T 'upd.checkTitle'), 'OK', 'Information') | Out-Null } catch { }
        return
    }
    try { if ($null -ne $Owner) { $Owner.Close() } } catch { }
    if ($Key -eq 'freespace') {
        try { Show-Maintenance -PresetTemp } catch { try { Show-Maintenance } catch { Show-Error (T 'err.fixPanel') $_ } }
        return
    }
    if ($Key -eq 'maintenance') {
        try { Show-Maintenance } catch { Show-Error (T 'err.fixPanel') $_ }
        return
    }
    if ($Key -eq 'taskmgr') {
        # a view, not a switch: this only opens the place where programs are turned off
        $opened = $false
        try {
            Start-Process -FilePath 'taskmgr.exe' -ArgumentList '/0', '/startup' -ErrorAction Stop | Out-Null
            $opened = $true
        } catch { $opened = $false }
        if (-not $opened) { try { Start-Process -FilePath 'taskmgr.exe' -ErrorAction Stop | Out-Null } catch { } }
        return
    }
    if ($Key -eq 'bitlocker') {
        # opens the Windows page and stops there: turning encryption on is his call
        $opened = $false
        try { Start-Process -FilePath 'control.exe' -ArgumentList '/name Microsoft.BitLockerDriveEncryption' -ErrorAction Stop | Out-Null; $opened = $true } catch { $opened = $false }
        if (-not $opened) { try { Start-Process 'ms-settings:deviceencryption' | Out-Null; $opened = $true } catch { $opened = $false } }
        if (-not $opened) { try { Start-Process 'ms-settings:' | Out-Null } catch { } }
        return
    }
}

function Show-Settings {
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = (T 'dlg.settings.title')
    $dlg.ClientSize = New-Object System.Drawing.Size(430, 196)
    $dlg.StartPosition = 'CenterParent'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.ShowInTaskbar = $false
    $dlg.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $dlg.BackColor = [System.Drawing.Color]::FromArgb(244, 246, 248)

    $lLang = New-Object System.Windows.Forms.Label
    $lLang.Text = (T 'dlg.settings.language')
    $lLang.Location = New-Object System.Drawing.Point(18, 22)
    $lLang.AutoSize = $true
    $dlg.Controls.Add($lLang)

    $cLang = New-Object System.Windows.Forms.ComboBox
    $cLang.Location = New-Object System.Drawing.Point(120, 18)
    $cLang.Size = New-Object System.Drawing.Size(220, 22)
    $cLang.DropDownStyle = 'DropDownList'
    $null = $cLang.Items.Add('English')
    $null = $cLang.Items.Add('العربية')
    if (Test-ArabicMode) { $cLang.SelectedIndex = 1 } else { $cLang.SelectedIndex = 0 }
    $dlg.Controls.Add($cLang)

    $lNote = New-Object System.Windows.Forms.Label
    $lNote.Text = (T 'dlg.settings.languageNote')
    $lNote.Location = New-Object System.Drawing.Point(18, 54)
    $lNote.Size = New-Object System.Drawing.Size(396, 62)
    $lNote.ForeColor = [System.Drawing.Color]::FromArgb(71, 85, 105)
    $dlg.Controls.Add($lNote)

    $bSave = New-Object System.Windows.Forms.Button
    $bSave.Text = (T 'dlg.settings.save')
    $bSave.Location = New-Object System.Drawing.Point(216, 140)
    $bSave.Size = New-Object System.Drawing.Size(94, 30)
    $bSave.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
    $bSave.ForeColor = [System.Drawing.Color]::White
    $bSave.FlatStyle = 'Flat'
    $bSave.FlatAppearance.BorderSize = 0
    $dlg.Controls.Add($bSave)

    $bCancel = New-Object System.Windows.Forms.Button
    $bCancel.Text = (T 'dlg.settings.cancel')
    $bCancel.Location = New-Object System.Drawing.Point(318, 140)
    $bCancel.Size = New-Object System.Drawing.Size(94, 30)
    $dlg.Controls.Add($bCancel)

    $bSave.Add_Click({
        try {
            $want = 'en'
            if ($cLang.SelectedIndex -eq 1) { $want = 'ar' }
            $script:Lang = $want
            $saved = Set-Setting 'language' $want
            Log-Line ('settings: language ' + $want + ', saved=' + [string]$saved)
            Apply-Language
            $dlg.Text = (T 'dlg.settings.title')
            if (-not $saved) {
                try { [System.Windows.Forms.MessageBox]::Show((T 'dlg.saveFailed'), 'PC Care', 'OK', 'Warning') | Out-Null } catch { }
            }
            $dlg.Close()
        } catch { }
    })

    $bCancel.Add_Click({ try { $dlg.Close() } catch { } })

    try { $null = $dlg.ShowDialog($form) } catch { }
    try { $dlg.Dispose() } catch { }
}

function Set-Status {
    param([string]$Text)
    try { $lblStatus.Text = $Text } catch { }
    Log-Line ('UI: ' + $Text)
}

function Set-Working {
    param([string]$Text)
    $S['Busy'] = $true
    Set-Status $Text
    $bar.Visible = $true
    $btnScan.Enabled = $false
    $btnStop.Enabled = $false
    $btnInstall.Enabled = $false
    $btnAll.Enabled = $false
    $btnBackup.Enabled = $false
    $btnFixAll.Enabled = $false
    $cmbFilter.Enabled = $false
    try { $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor } catch { }
    try { [System.Windows.Forms.Application]::DoEvents() } catch { }
}

function Set-Ready {
    param([string]$Text)
    $S['Busy'] = $false
    $bar.Visible = $false
    $btnScan.Enabled = $true
    $btnStop.Enabled = $false
    $btnBackup.Enabled = $true
    $btnFixAll.Enabled = $true
    $cmbFilter.Enabled = $true
    if ($lvUpdates.Items.Count -gt 0) { $btnAll.Enabled = $true } else { $btnAll.Enabled = $false }
    try { $form.Cursor = [System.Windows.Forms.Cursors]::Default } catch { }
    if ($Text) { Set-Status $Text }
    Update-InstallButton
}

function Update-DevicesSummary {
    try {
        $n = 0
        $up = 0
        try { $n = @($S['Devices']).Count } catch { $n = 0 }
        try { $up = @($S['Updates']).Count } catch { $up = 0 }
        if ($n -le 0) { $lblDevSummary.Text = (T 'dev.sumNone'); return }
        $lblDevSummary.Text = (Get-DeviceSummaryText -Devices $S['Devices'] -Updates $up)
    } catch { }
}

function Update-ReportTabLine {
    try {
        $dir = [string]$S['OutDir']
        $last = $null
        if ($dir -and (Test-Path -LiteralPath $dir)) {
            $last = Get-ChildItem -LiteralPath $dir -Filter '*.html' -ErrorAction SilentlyContinue |
                    Sort-Object LastWriteTime -Descending | Select-Object -First 1
        }
        if ($null -ne $last) {
            $lblRepPath.Text = (T-Fmt 'rep.lastOne' @([string]$last.LastWriteTime.ToString('yyyy-MM-dd HH:mm')))
        } else {
            $lblRepPath.Text = (T 'rep.noneYet')
        }
    } catch { }
}

function Update-InstallButton {
    $n = 0
    foreach ($it in $lvUpdates.Items) {
        if ($it.Checked) { $n = $n + 1 }
    }
    $state = Get-InstallButtonState -Ticked $n -Busy ([bool]$S['Busy'])
    # only "nothing is ticked" disables this button. A busy program does not:
    # a button that looks pressable and does nothing is what a dead button feels
    # like, so a press during a busy moment answers with words instead.
    $wasOn = $true
    try { $wasOn = [bool]$btnInstall.Enabled } catch { $wasOn = $true }
    try { $btnInstall.Enabled = [bool]$state.enabled } catch { }
    try {
        if ($n -gt 0) { $btnInstall.Text = (T-Fmt 'btn.installN' @([string]$n)) }
        else { $btnInstall.Text = (T 'btn.install') }
    } catch { }
    $isOn = [bool]$state.enabled
    if ($wasOn -ne $isOn) { Log-Line ('install button: ' + [string]$n + ' ticked, enabled=' + [string]$isOn + ', busy=' + [string]$S['Busy']) }
}

function Show-Notice {
    # Every box that would stand in front of somebody goes through here. A
    # render has nobody to dismiss one, so it writes the words down instead and
    # carries on: a build machine must never wait on a dialog.
    param([string]$Text, [string]$Title = 'PC Care', [string]$Icon = 'Information')
    if ($script:RenderMode) {
        $one = ''
        try { $one = (Get-OneLine ([string]$Text)) } catch { $one = [string]$Text }
        Log-Line ('render: a message was not shown: ' + $one)
        return
    }
    try { [System.Windows.Forms.MessageBox]::Show($Text, $Title, 'OK', $Icon) | Out-Null } catch { }
}

function Show-Error {
    param([string]$What, $Err)
    $msg = ''
    if ($Err) {
        try { $msg = [string]$Err.Exception.Message } catch { $msg = [string]$Err }
    }
    Log-Line ('ERROR ' + $What + ': ' + $msg)
    Set-Ready ($What + ' ' + $msg)
    Show-Notice ($What + "`r`n`r`n" + $msg) 'PC Care' 'Error'
}

function Find-DeviceForUpdate {
    param($Update)
    $hw = [string]$Update.HardwareId
    if (-not $hw) { return $null }
    $parts = @($hw -split ';')
    foreach ($d in $S['Devices']) {
        $have = [string]$d.HardwareId
        if (-not $have) { continue }
        $haveUp = $have.ToUpperInvariant()
        foreach ($p in $parts) {
            $q = ([string]$p).Trim().ToUpperInvariant()
            if ($q -and $haveUp.Contains($q)) { return $d }
        }
    }
    return $null
}

function Fill-DeviceList {
    if ($null -eq $S['Devices']) { return }

    $modeIdx = 0
    try { $modeIdx = [int]$cmbFilter.SelectedIndex } catch { $modeIdx = 0 }

    $withUpdate = @{}
    foreach ($u in $S['Updates']) {
        if ($u.DeviceName) { $withUpdate[[string]$u.DeviceName] = $true }
    }

    $lvDevices.BeginUpdate()
    $lvDevices.Items.Clear()
    $shown = 0

    foreach ($d in $S['Devices']) {
        $show = $true
        if ($modeIdx -eq 1) {
            $show = $false
            if ($withUpdate.ContainsKey([string]$d.Name)) { $show = $true }
        }
        if ($modeIdx -eq 2) {
            $show = $false
            if ($d.Status -and $d.Status -ne 'OK') { $show = $true }
        }
        if (-not $show) { continue }

        $shown = $shown + 1
        # a row that is flagged says why, on the row, in a few words
        $statusCell = (Get-StatusText ([string]$d.Status))
        $why = ''
        try { $why = [string]$d.CodeText } catch { $why = '' }
        if (-not $why -and $withUpdate.ContainsKey([string]$d.Name)) { $why = (T 'dev.whyUpdate') }
        if ($why) { $statusCell = $why }
        $it = New-Object System.Windows.Forms.ListViewItem([string]$d.Name)
        $null = $it.SubItems.Add($statusCell)
        $null = $it.SubItems.Add([string]$d.Version)
        $null = $it.SubItems.Add([string]$d.Date)
        $null = $it.SubItems.Add([string]$d.Provider)
        if ($d.Status -and $d.Status -ne 'OK') {
            $it.ForeColor = [System.Drawing.Color]::FromArgb(179, 38, 30)
        }
        $it.Tag = $d
        $null = $lvDevices.Items.Add($it)
    }

    $lvDevices.EndUpdate()
    # the scrollbar has just appeared or gone, so the last column is refitted
    try { Fit-ListColumns $lvDevices } catch { }
    $S['Shown'] = $shown
    try { Update-DevicesSummary } catch { }
}

function Start-WorkerProcess {
    param([string]$Task, [string]$OutPath, [string]$PicksPath, [switch]$Elevated)

    $launch = Get-WorkerLaunch -Task $Task -OutPath $OutPath -PicksPath $PicksPath

    if ($Elevated) {
        $S['WorkerProc'] = $null
        $S['LastLaunchError'] = ''
        # -Verb RunAs and -WindowStyle cannot be asked for together: Windows
        # rejects the pair, and the failure used to end in a status line nobody
        # reads. The exe worker is a windowed program, so it needs no style, and
        # the script worker gets its hidden window through its own arguments.
        try {
            $proc = $null
            if ($launch.IsExe) {
                $proc = Start-Process -FilePath $launch.FileName -ArgumentList ([string]$launch.Arguments) -Verb RunAs -PassThru -ErrorAction Stop
            } else {
                $proc = Start-Process -FilePath 'powershell.exe' -ArgumentList ('-NoProfile -WindowStyle Hidden ' + [string]$launch.Arguments) -Verb RunAs -PassThru -ErrorAction Stop
            }
            $pidText = ''
            try { if ($null -ne $proc) { $pidText = [string]$proc.Id } } catch { $pidText = '' }
            Log-Line ('Background task started (elevated): ' + $Task + ' pid ' + $pidText)
            return $true
        } catch {
            $code = 0
            try { $code = [int]$_.Exception.NativeErrorCode } catch { $code = 0 }
            $S['LastLaunchError'] = [string]$_.Exception.Message
            Log-Line ('Elevated start failed, code ' + [string]$code + ': ' + $_.Exception.Message)
            if ($code -eq 1223) {
                Log-Line 'install: the administrator prompt was refused, nothing was installed'
                $S['LastLaunchError'] = ''
                return $false
            }
            try {
                $proc2 = $null
                if ($launch.IsExe) {
                    $proc2 = Start-Process -FilePath $launch.FileName -ArgumentList ([string]$launch.Arguments) -Verb RunAs -PassThru -ErrorAction Stop
                } else {
                    $proc2 = Start-Process -FilePath 'powershell.exe' -ArgumentList ('-NoProfile -WindowStyle Hidden ' + [string]$launch.Arguments) -Verb RunAs -PassThru -ErrorAction Stop
                }
                $pidText2 = ''
                try { if ($null -ne $proc2) { $pidText2 = [string]$proc2.Id } } catch { }
                Log-Line ('Background task started (elevated, second attempt): ' + $Task + ' pid ' + $pidText2)
                $S['LastLaunchError'] = ''
                return $true
            } catch {
                $S['LastLaunchError'] = [string]$_.Exception.Message
                Log-Line ('Elevated start failed again: ' + $_.Exception.Message)
                return $false
            }
        }
    }

    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = [string]$launch.FileName
        $psi.Arguments = [string]$launch.Arguments
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        foreach ($k in $launch.Env.Keys) { try { $psi.EnvironmentVariables[[string]$k] = [string]$launch.Env[$k] } catch { } }
        $proc = [System.Diagnostics.Process]::Start($psi)
        $S['WorkerProc'] = $proc
        Log-Line ('Background task started: ' + $Task + ' (pid ' + [string]$proc.Id + ')')
        return $true
    } catch {
        Log-Line ('Background task failed to start: ' + $_.Exception.Message)
        return $false
    }
}

function Start-Timer {
    if ($null -eq $S['Timer']) {
        $t = New-Object System.Windows.Forms.Timer
        $t.Interval = 800
        $t.Add_Tick({ On-Tick })
        $S['Timer'] = $t
    }
    $S['WorkerStart'] = Get-Date
    try { $S['Timer'].Start() } catch { }
}

function On-Tick {
    try {
        $out = [string]$S['WorkerOut']
        if (-not $out) {
            try { $S['Timer'].Stop() } catch { }
            return
        }

        $exists = $false
        try { $exists = Test-Path -LiteralPath $out } catch { $exists = $false }

        if (-not $exists) {
            $secs = 0
            try { $secs = ((Get-Date) - $S['WorkerStart']).TotalSeconds } catch { $secs = 0 }
            $kindNow = [string]$S['WorkerKind']
            # a running worker that has written nothing yet still gets a line on
            # the screen, so waiting never looks like nothing happening
            if ($kindNow -eq 'Install' -and $secs -gt 20 -and $secs -lt 25) {
                Set-Status (T 'install.waiting')
            }
            $limit = 420
            if ($kindNow -eq 'Backup') { $limit = 900 }
            if ($kindNow -eq 'Install') { $limit = 1800 }
            if ($secs -gt $limit) {
                try { $S['Timer'].Stop() } catch { }
                $S['WorkerOut'] = ''
                Log-Line ('worker timeout: ' + $kindNow + ' after ' + [string][int]$secs + ' seconds')
                if ($kindNow -eq 'Backup') {
                    Set-Ready (T 'status.timeoutBackup')
                } elseif ($kindNow -eq 'Install') {
                    Set-Ready (T 'status.timeoutInstall')
                } else {
                    Set-Ready (T 'status.timeoutTask')
                }
            }
            return
        }

        try { $S['Timer'].Stop() } catch { }

        $data = $null
        try {
            $raw = [System.IO.File]::ReadAllText($out, [System.Text.Encoding]::UTF8)
            $data = $raw | ConvertFrom-Json
        } catch { $data = $null }
        try { Remove-Item -LiteralPath $out -ErrorAction SilentlyContinue } catch { }

        $kind = [string]$S['WorkerKind']
        $S['WorkerOut'] = ''

        if ($null -eq $data) {
            Set-Ready (T 'status.resultUnreadable')
            return
        }

        if ($kind -eq 'Install') { Apply-InstallResult $data }
        elseif ($kind -eq 'Backup') { Apply-BackupResult $data }
        else { Apply-SearchResult $data }
    } catch {
        try { $S['Timer'].Stop() } catch { }
        $S['WorkerOut'] = ''
        Set-Ready (T-Fmt 'status.problemReading' @($_.Exception.Message))
    }
}

function Merge-WorkerLog {
    param($Data)
    try {
        if ($Data.log) {
            foreach ($l in @($Data.log)) {
                if ($l) { $null = $script:LogLines.Add([string]$l) }
            }
        }
        if ($Data.warn) {
            foreach ($w in @($Data.warn)) {
                if ($w) { $null = $script:Warnings.Add([string]$w) }
            }
        }
    } catch { }
}

function Apply-SearchResult {
    param($Data)

    Merge-WorkerLog $Data

    $S['Updates'] = New-Object System.Collections.ArrayList
    $lvUpdates.BeginUpdate()
    $lvUpdates.Items.Clear()

    $items = @()
    if ($Data.items) { $items = @($Data.items) }

    $n = 0
    foreach ($u in $items) {
        $n = $n + 1
        $title = ''
        if ($u.title) { $title = [string]$u.title }

        $rec = [pscustomobject]@{
            Index       = $n
            Title       = $title
            Version     = (Get-VersionFromTitle $title)
            Provider    = [string]$u.provider
            Class       = [string]$u.class
            HardwareId  = [string]$u.hwid
            MaxVersion  = [string]$u.maxver
            SupportUrl  = [string]$u.supporturl
            VersionDate = [string]$u.verDate
            SizeText    = (Get-SizeText $u.sizeBytes)
            DeviceName  = ''
            Reboot      = [bool]$u.reboot
        }

        $dev = Find-DeviceForUpdate $rec
        if ($dev) { $rec.DeviceName = [string]$dev.Name }
        $null = $S['Updates'].Add($rec)

        $it = New-Object System.Windows.Forms.ListViewItem('')
        $null = $it.SubItems.Add($title)
        $null = $it.SubItems.Add([string]$rec.Version)
        $sizeCell = [string]$rec.SizeText
        if (Test-ArabicMode) { $sizeCell = (Format-BidiWhole $sizeCell) }
        $null = $it.SubItems.Add($sizeCell)
        $null = $it.SubItems.Add([string]$rec.DeviceName)
        $it.Tag = $rec
        $null = $lvUpdates.Items.Add($it)
    }

    $lvUpdates.EndUpdate()
    try { Fit-ListColumns $lvUpdates } catch { }

    Log-Line ('search result: ' + [string]$n + ' driver update(s) offered; search ok=' + [string]([bool]$Data.ok))
    if ($Data.error) { Log-Line ('search error: ' + [string]$Data.error) }

    $S['WuInfo'] = @{ criteria = [string]$Data.criteria; error = [string]$Data.error; ok = [bool]$Data.ok }
    $S['WuRawCount'] = 0
    try { $S['WuRawCount'] = [int]$Data.rawCount } catch { $S['WuRawCount'] = 0 }

    Fill-DeviceList

    if ($n -gt 0) {
        $btnAll.Text = (T 'btn.selectAll')
        Set-Ready (T-Fmt 'status.updatesAvailable' @([string]$n))
        $lblSummary.Text = (T-Fmt 'status.updatesSummary' @([string]$n))
    } elseif ([bool]$Data.ok) {
        Set-Ready (T 'status.noUpdates')
        $lblSummary.Text = (T 'status.noUpdatesLong')
    } else {
        $msg = (T 'status.wuFailed')
        if ($Data.error) { $msg = $msg + ' ' + [string]$Data.error }
        Set-Ready $msg
        $lblSummary.Text = (T 'status.wuFailedSummary')
    }
}

function Apply-InstallResult {
    param($Data)

    Merge-WorkerLog $Data

    $b = $null
    if ($Data.backup) { $b = $Data.backup }
    if ($b) { $S['Backup'] = $b }

    $blocked = ''
    try { $blocked = [string]$Data.blocked } catch { $blocked = '' }

    if ($blocked -eq 'backup') {
        $S['Mode'] = 'Scan'
        $reason = ''
        if ($b) { $reason = [string]$b.error }
        if (-not $reason) { $reason = [string]$Data.error }
        if (-not $reason) { $reason = 'The backup did not finish.' }
        Set-Ready (T 'dlg.nothingInstalled')
        $ask = 'Nothing was installed. The PC is exactly as it was.' + "`r`n`r`n" + 'The backup did not work: ' + $reason + "`r`n`r`n" + 'Install the selected updates anyway, without a backup?'
        $ans = 'No'
        try { $ans = ([System.Windows.Forms.MessageBox]::Show($ask, (T 'dlg.backupBlocked.title'), 'YesNo', 'Warning', 'No')).ToString() } catch { $ans = 'No' }
        if ($ans -ne 'Yes') { return }

        $pickPath = [string]$S['PickPath']
        $titles = @()
        foreach ($it in $lvUpdates.Items) { if ($it.Checked) { $titles = $titles + [string]$it.Tag.Title } }
        if ($titles.Count -eq 0 -or -not $pickPath) {
            Set-Ready (T 'dlg.selectionLost')
            return
        }
        try {
            $json = @{ titles = $titles; skipBackup = $true } | ConvertTo-Json -Depth 4
            [System.IO.File]::WriteAllText($pickPath, $json, (New-Object System.Text.UTF8Encoding($false)))
        } catch {
            Show-Error (T 'status.prepareFail') $_
            return
        }

        $S['Mode'] = 'Install'
        Set-Working (T 'status.installingNoBk')
        $out = Join-Path $env:TEMP ('drivertool-install-' + [guid]::NewGuid().ToString('N') + '.json')
        $S['WorkerOut'] = $out
        $S['WorkerKind'] = 'Install'
        $needElevation = $true
        if (Test-Admin) { $needElevation = $false }
        Log-Line 'install: retrying without a backup'
        $ok = Start-WorkerProcess -Task 'Install' -OutPath $out -PicksPath $pickPath -Elevated:$needElevation
        if (-not $ok) { Set-Ready (T 'status.installNotStart') } else { Start-Timer }
        return
    }

    $results = New-Object System.Collections.ArrayList
    $items = @()
    if ($Data.results) { $items = @($Data.results) }
    foreach ($r in $items) {
        $code = -1
        try { $code = [int]$r.code } catch { $code = -1 }
        $null = $results.Add(@{
            title    = [string]$r.title
            download = [string]$r.download
            install  = [string]$r.install
            hresult  = [string]$r.hresult
            reboot   = [bool]$r.reboot
            note     = [string]$r.note
            code     = $code
        })
    }
    $S['InstallResults'] = $results

    # One line per driver this run actually put on the machine, written now
    # because this is the only moment the device, the version that was there and
    # the backup folder are all known together.
    $recs = @()
    $bk = ''
    try { if ($S['Backup']) { $bk = [string]$S['Backup']['folder'] } } catch { $bk = '' }
    foreach ($r in $results) {
        $code = -1
        try { $code = [int]$r['code'] } catch { $code = -1 }
        if (-not ($code -eq 2 -or $code -eq 3)) { continue }
        $u = $null
        try { foreach ($x in $S['Updates']) { if ([string]$x.Title -eq [string]$r['title']) { $u = $x; break } } } catch { $u = $null }
        $dev = ''
        $ver = ''
        if ($u) { $dev = [string]$u.DeviceName; $ver = [string]$u.Version }
        $inst = ''
        $oldVer = ''
        $oldInf = ''
        foreach ($d in @($S['Before'])) {
            if ($dev -and [string]$d.Name -eq $dev) { $inst = [string]$d.InstanceId; $oldVer = [string]$d.Version; $oldInf = [string]$d.Inf; break }
        }
        $recs = $recs + @{ time = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'); device = $dev; instance = $inst; installed = $ver; was = $oldVer; inf = $oldInf; backup = $bk; title = [string]$r['title'] }
    }
    if ($recs.Count -gt 0) { Add-InstallJournal -Entries $recs }

    $S['Devices'] = Get-Inventory
    $S['Changes'] = Compare-Inventory -Before $S['Before'] -After $S['Devices']
    Fill-DeviceList

    $okCount = 0
    $failCount = 0
    $reboot = $false
    try { $reboot = [bool]$Data.rebootRequired } catch { $reboot = $false }
    foreach ($r in $results) {
        if ([int]$r['code'] -eq 2 -or [int]$r['code'] -eq 3) { $okCount = $okCount + 1 } else { $failCount = $failCount + 1 }
    }

    Log-Line ('install result: ' + [string]$okCount + ' succeeded, ' + [string]$failCount + ' not installed, restart needed=' + [string]$reboot)

    $path = ''
    try { $path = Write-Reports -State $S -OutDir $S['OutDir'] -Stamp $S['Stamp'] } catch {
        Warn-Line ('Report failed: ' + $_.Exception.Message)
    }

    foreach ($it in $lvUpdates.Items) { $it.Checked = $false }
    $btnAll.Text = (T 'btn.selectAll')
    Update-InstallButton

    $sum = (T-Fmt 'dlg.done.installed' @([string]$okCount, [string]$results.Count))
    if ($failCount -gt 0) { $sum = $sum + ' ' + (T-Fmt 'dlg.done.failed' @([string]$failCount)) }
    if ($S['Changes'].Count -gt 0) { $sum = $sum + ' ' + (T-Fmt 'dlg.done.changed' @([string]$S['Changes'].Count)) }
    if ($reboot) { $sum = $sum + ' ' + (T 'dlg.done.restart') }
    Set-Ready $sum
    $lblSummary.Text = $sum

    $body = $sum + "`r`n`r`n"
    if ($Data.error) { $body = $body + (T-Fmt 'dlg.message' @([string]$Data.error)) + "`r`n`r`n" }
    if ($path) { $body = $body + (T-Fmt 'dlg.done.report' @($path)) }
    if ($b -and [bool]$b.ok) { $body = $body + "`r`n" + (T-Fmt 'dlg.done.backup' @([string]$b.folder)) }

    try { [System.Windows.Forms.MessageBox]::Show($body, (T 'dlg.done.title'), 'OK', 'Information') | Out-Null } catch { }
    if ($path) { try { Start-Process -FilePath $path | Out-Null } catch { } }
}

function Apply-BackupResult {
    param($Data)

    Merge-WorkerLog $Data

    $b = $null
    if ($Data.backup) { $b = $Data.backup }
    if ($b) { $S['Backup'] = $b }

    if ($b -and [bool]$b.ok) {
        $files = [string]$b.files
        $size = Get-SizeText $b.size
        $folder = [string]$b.folder
        Set-Ready (T-Fmt 'status.backupDone' @($folder))
        $body = T-Fmt 'dlg.backupDone.body' @($files, $size, $folder, [string]$b.restorePoint)
        $ans = 'No'
        try { $ans = ([System.Windows.Forms.MessageBox]::Show($body, (T 'dlg.backupDone.title'), 'YesNo', 'Information', 'Yes')).ToString() } catch { $ans = 'No' }
        if ($ans -eq 'Yes') {
            try { Start-Process -FilePath $folder | Out-Null } catch { }
        }
    } else {
        $reason = (T 'status.noFinish')
        if ($b) { if ($b.error) { $reason = [string]$b.error } }
        if (-not $reason) { $reason = [string]$Data.error }
        if (-not $reason) { $reason = (T 'status.noReason') }
        Set-Ready (T 'status.backupFailed')
        try { [System.Windows.Forms.MessageBox]::Show((T-Fmt 'dlg.backupFailed.body' @($reason)), (T 'dlg.backupFailed.title'), 'OK', 'Error') | Out-Null } catch { }
    }
}

function Stop-Scan {
    if (-not $S['Busy']) { return }

    $p = $S['WorkerProc']
    $killed = $false
    if ($null -ne $p) {
        try {
            if (-not $p.HasExited) { $p.Kill(); $killed = $true }
        } catch { }
    }

    try { if ($S['Timer']) { $S['Timer'].Stop() } } catch { }
    $out = [string]$S['WorkerOut']
    if ($out) {
        try { Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue } catch { }
    }
    $S['WorkerOut'] = ''
    $S['WorkerProc'] = $null
    $S['WorkerKind'] = ''

    Log-Line ('scan: stopped by the user, process killed=' + [string]$killed)
    if ($killed) {
        Set-Ready (T 'status.scanStopped')
    } else {
        Set-Ready (T 'status.stopped')
    }
}

function Start-Search {
    if ($S['Busy']) { return }
    if (-not (Test-Path -LiteralPath ([string]$S['ScriptPath']))) {
        Set-Ready 'PCCare.ps1 is missing next to the program. Keep PCCare.ps1 in the same folder as PCCare.exe.'
        return
    }
    Log-Line 'search: asking Windows Update for driver updates'
    Set-Working (T 'status.scanning')
    $btnStop.Enabled = $true
    $out = Join-Path $env:TEMP ('drivertool-search-' + [guid]::NewGuid().ToString('N') + '.json')
    $S['WorkerOut'] = $out
    $S['WorkerKind'] = 'Search'
    $ok = Start-WorkerProcess -Task 'Search' -OutPath $out -PicksPath ''
    if (-not $ok) {
        Set-Ready (T 'status.scanNotStart')
        return
    }
    Start-Timer
}

function Start-Install {
    if ($S['Busy']) {
        Log-Line 'install: ignored, another task is still running'
        Set-Ready (T 'install.noStartBusy')
        try { [System.Windows.Forms.MessageBox]::Show((T 'install.noStartBusy'), (T 'install.noStartTitle'), 'OK', 'Information') | Out-Null } catch { }
        return
    }
    if (-not (Test-Path -LiteralPath ([string]$S['ScriptPath']))) {
        Log-Line ('install: the script is not next to the program: ' + [string]$S['ScriptPath'])
        Set-Ready (T 'install.noStartScript')
        try { [System.Windows.Forms.MessageBox]::Show((T 'install.noStartScript'), (T 'install.noStartTitle'), 'OK', 'Warning') | Out-Null } catch { }
        return
    }

    $picked = New-Object System.Collections.ArrayList
    foreach ($it in $lvUpdates.Items) {
        if ($it.Checked) { $null = $picked.Add($it.Tag) }
    }

    if ($picked.Count -eq 0) {
        Log-Line 'install: nothing was ticked'
        Set-Ready (T 'install.nothingTicked')
        try { [System.Windows.Forms.MessageBox]::Show((T 'install.nothingTicked'), 'PC Care', 'OK', 'Information') | Out-Null } catch { }
        return
    }

    $list = ''
    foreach ($p in $picked) { $list = $list + '   - ' + [string]$p.Title + "`r`n" }

    $msg = (T-Fmt 'dlg.confirmInstall.body' @([string]$picked.Count, $list)) + "`r`n"
    $ans = 'No'
    try { $ans = ([System.Windows.Forms.MessageBox]::Show($msg, (T 'dlg.confirmInstall.title'), 'YesNo', 'Question', 'No')).ToString() } catch { $ans = 'No' }
    if ($ans -ne 'Yes') { return }

    $titles = @()
    foreach ($p in $picked) { $titles = $titles + [string]$p.Title }

    $pickPath = Join-Path $env:TEMP ('drivertool-pick-' + [guid]::NewGuid().ToString('N') + '.json')
    try {
        $json = @{ titles = $titles; skipBackup = $false } | ConvertTo-Json -Depth 4
        [System.IO.File]::WriteAllText($pickPath, $json, (New-Object System.Text.UTF8Encoding($false)))
        $S['PickPath'] = $pickPath
    } catch {
        Show-Error (T 'status.prepareFail') $_
        return
    }

    Log-Line ('install: ' + [string]$picked.Count + ' update(s) chosen in the window')
    foreach ($p in $picked) { Log-Line ('install pick: ' + [string]$p.Title) }

    $S['Before'] = $S['Devices']
    $S['InstallResults'] = New-Object System.Collections.ArrayList
    $S['Changes'] = New-Object System.Collections.ArrayList
    $S['Mode'] = 'Install'

    Set-Working (T-Fmt 'status.installing' @([string]$picked.Count))
    $out = Join-Path $env:TEMP ('drivertool-install-' + [guid]::NewGuid().ToString('N') + '.json')
    $S['WorkerOut'] = $out
    $S['WorkerKind'] = 'Install'

    $needElevation = $true
    if (Test-Admin) { $needElevation = $false }
    if ($needElevation) { Log-Line 'install: asking Windows for administrator rights (UAC)' }
    else { Log-Line 'install: already running as administrator' }

    $ok = Start-WorkerProcess -Task 'Install' -OutPath $out -PicksPath $pickPath -Elevated:$needElevation
    if (-not $ok) {
        # the reason is already in the log; it has to be on the screen too
        $why = (T 'install.noStartPerm')
        $lastErr = ''
        try { $lastErr = [string]$S['LastLaunchError'] } catch { $lastErr = '' }
        if ($lastErr) { $why = (T-Fmt 'install.noStartOther' @($lastErr)) }
        Log-Line ('install: the background step did not start: ' + $why)
        Set-Ready $why
        try { [System.Windows.Forms.MessageBox]::Show($why, (T 'install.noStartTitle'), 'OK', 'Warning') | Out-Null } catch { }
        return
    }
    Set-Ready (T 'install.running')
    Start-Timer
}

function Start-Backup {
    if ($S['Busy']) { return }
    if (-not (Test-Path -LiteralPath ([string]$S['ScriptPath']))) {
        Set-Ready 'PCCare.ps1 is missing next to the program. Keep PCCare.ps1 in the same folder as PCCare.exe.'
        return
    }
    Set-Working (T 'status.backupWorking')
    Log-Line 'backup: asked for from the window'
    $out = Join-Path $env:TEMP ('drivertool-backup-' + [guid]::NewGuid().ToString('N') + '.json')
    $S['WorkerOut'] = $out
    $S['WorkerKind'] = 'Backup'
    $needElevation = $true
    if (Test-Admin) { $needElevation = $false }
    $ok = Start-WorkerProcess -Task 'Backup' -OutPath $out -PicksPath '' -Elevated:$needElevation
    if (-not $ok) {
        Set-Ready (T 'status.backupNotStart')
        return
    }
    Start-Timer
}

function On-Shown {
    try {
        Set-Working (T 'status.readingDevices')
        $S['Sys'] = Get-SystemFacts
        $machine = ([string]$S['Sys'].Maker + ' ' + [string]$S['Sys'].ModelExact).Trim()
        if (-not $machine) { $machine = [string]$env:COMPUTERNAME }
        $lblMachine.Text = $machine
        try {
            if ($null -eq $script:MachineTip) {
                $script:MachineTip = New-Object System.Windows.Forms.ToolTip
            }
            $script:MachineTip.SetToolTip($lblMachine, $machine)
        } catch { }

        $S['Devices'] = Get-Inventory
        Update-DeviceScreen
        $devCount = 0
        try { $devCount = [int]@($S['Devices']).Count } catch { $devCount = 0 }
        if ($devCount -eq 0) {
            # the read has not landed: the screen says so and Windows is asked
            # again on a timer, instead of the window staying shut until it does
            Start-DeviceRetry
        }
    } catch {
        Show-Error 'Could not read the devices on this PC.' $_
    }
}

function Get-UpdateCachePath {
    return (Join-Path (Get-DataDir) 'update-check.json')
}

function Read-UpdateCache {
    $p = Get-UpdateCachePath
    if (-not $p) { return $null }
    try {
        if (-not (Test-Path -LiteralPath $p)) { return $null }
        $raw = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8)
        return ($raw | ConvertFrom-Json)
    } catch { return $null }
}

function Save-UpdateCache {
    param($Data)
    $p = Get-UpdateCachePath
    if (-not $p) { return }
    try {
        $json = @{
            ok = [bool]$Data.ok; latest = [string]$Data.latest; zipName = [string]$Data.zipName
            zipUrl = [string]$Data.zipUrl; sumsUrl = [string]$Data.sumsUrl
            pageUrl = [string]$Data.pageUrl; checkedAt = [string]$Data.checkedAt
        } | ConvertTo-Json
        [System.IO.File]::WriteAllText($p, $json, (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
}

function Apply-UpdateInfo {
    param($Data)
    if ($null -eq $Data) { return }
    if (-not [bool]$Data.ok) { return }

    $latest = [string]$Data.latest
    if (-not $latest) { return }

    $S['UpdateInfo'] = @{
        latest = $latest; zipName = [string]$Data.zipName; zipUrl = [string]$Data.zipUrl
        sumsUrl = [string]$Data.sumsUrl; pageUrl = [string]$Data.pageUrl; checkedAt = [string]$Data.checkedAt
    }

    $newer = $false
    try {
        $clean = ($latest -replace '^[vV]', '')
        $newer = ((Compare-DriverVersion ([string]$ScriptVersion) $clean) -lt 0)
    } catch { $newer = $false }

    Log-Line ('update: this is ' + $ScriptVersion + ', GitHub has ' + $latest + ', newer=' + [string]$newer)

    if ($newer) {
        $lblUpdate.Text = (T-Fmt 'status.updateFound' @($latest))
        $lblUpdate.Visible = $true
        $btnDownload.Visible = $true
    } else {
        $lblUpdate.Visible = $false
        $btnDownload.Visible = $false
    }
}

function Invoke-UpdateApplyAsk {
    # The one question that stands between a downloaded release and this PC
    # changing. Default is No, and No changes nothing and says so.
    param($Data)
    if ($null -eq $Data) { return $false }
    $latest = ''
    try { $latest = [string]$Data.latest } catch { $latest = '' }
    $ans = 'No'
    try {
        $ans = ([System.Windows.Forms.MessageBox]::Show((T-Fmt 'dlg.update.apply.body' @($latest)), (T 'dlg.update.apply.title'), 'YesNo', 'Question', 'No')).ToString()
    } catch { $ans = 'No' }
    Log-Line ('update: the install question was answered ' + $ans)
    if ($ans -ne 'Yes') {
        Set-Status (T-Fmt 'status.updateReady' @($latest))
        return $false
    }
    if (Start-SelfUpdate $Data) {
        try { $form.Close() } catch { }
        return $true
    }
    return $false
}

function On-UpdateTick {
    try {
        $out = [string]$S['UpdateOut']
        if (-not $out) { try { $S['UpdateTimer'].Stop() } catch { }; return }

        $there = $false
        try { $there = Test-Path -LiteralPath $out } catch { $there = $false }
        if (-not $there) {
            $secs = 0
            try { $secs = ((Get-Date) - $S['UpdateStart']).TotalSeconds } catch { $secs = 0 }
            if ($secs -gt 90) {
                try { $S['UpdateTimer'].Stop() } catch { }
                $S['UpdateOut'] = ''
                Log-Line 'update check: no answer in 90 seconds, giving up quietly'
            }
            return
        }

        try { $S['UpdateTimer'].Stop() } catch { }
        $S['UpdateOut'] = ''

        $data = $null
        try { $data = ([System.IO.File]::ReadAllText($out, [System.Text.Encoding]::UTF8) | ConvertFrom-Json) } catch { $data = $null }
        try { Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue } catch { }
        if ($null -eq $data) { return }

        Merge-WorkerLog $data
        if ([bool]$data.ok) { Save-UpdateCache $data }
        Apply-UpdateInfo $data

        # The worker downloaded and checked the release. Applying it is the
        # window's job, and only when it was verified: no hash, no update.
        $doApply = $false
        try { $doApply = ([bool]$data.ok -and [bool]$data.newer -and [bool]$data.verified) } catch { $doApply = $false }
        if ($doApply) {
            $blocked = $false
            try { $blocked = (Test-UpdateBlocked ([string]$data.latest)) } catch { $blocked = $false }
            if ($blocked) {
                Log-Line 'update: this version was already tried in the last six hours, so it is not tried again'
                Set-Status (T-Fmt 'status.updateStaged' @([string]$data.latest))
            } else {
                # Only the Download update button can lead to an install, and only
                # after a second, explicit yes. A check that runs by itself never
                # changes anything on this PC, which is what the window says.
                $ask = $false
                try { $ask = [bool]$S['UpdateAskApply'] } catch { $ask = $false }
                $S['UpdateAskApply'] = $false
                if ($ask) {
                    $S['UpdateVerified'] = $data
                    Invoke-UpdateApplyAsk $data
                    return
                }
                Log-Line 'update: a newer version is available; an automatic check does not download or install it'
            }
        } else {
            $newer = $false
            try { $newer = [bool]$data.newer } catch { $newer = $false }
            if ($newer) {
                $why = ''
                try { $why = [string]$data.verifyError } catch { $why = '' }
                if ($why) {
                    Log-Line ('update: not applied, ' + $why)
                    Set-Status (T 'status.updateBadSum')
                }
            }
        }
    } catch { }
}

function Invoke-UpdateCheckNow {
    # One press, one answer. It starts the same background check the automatic
    # path uses, waits for it here with a deadline, and returns the verdict as
    # words. It never shows a dialog itself: the caller owns the words.
    param([int]$TimeoutSec = 90, $OnWait = $null)
    $out = @{ state = 'failed'; line = ''; latest = ''; newer = $false; why = ''; started = $false }

    $path = Join-Path $env:TEMP ('drivertool-update-' + [guid]::NewGuid().ToString('N') + '.json')
    try {
        $launch = Get-WorkerLaunch -Task 'UpdateCheck' -OutPath $path -PicksPath ''
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = [string]$launch.FileName
        $psi.Arguments = [string]$launch.Arguments
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        foreach ($k in $launch.Env.Keys) { try { $psi.EnvironmentVariables[[string]$k] = [string]$launch.Env[$k] } catch { } }
        $null = [System.Diagnostics.Process]::Start($psi)
        $out['started'] = $true
        Log-Line ('update check: started by the button, answer expected in ' + [string]$TimeoutSec + ' seconds at most')
    } catch {
        $msg = ''
        try { $msg = [string]$_.Exception.Message } catch { $msg = '' }
        Log-Line ('update check: the background check could not start: ' + $msg)
        $out['why'] = $msg
        $out['line'] = (T-Fmt 'upd.checkNoStart' @($msg))
        return $out
    }

    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    $began = Get-Date
    while ((Get-Date) -lt $deadline) {
        if (Test-Path -LiteralPath $path) { break }
        try { [System.Windows.Forms.Application]::DoEvents() } catch { }
        if ($null -ne $OnWait) {
            $secs = 0
            try { $secs = [int]((Get-Date) - $began).TotalSeconds } catch { $secs = 0 }
            try { & $OnWait $secs } catch { }
        }
        Start-Sleep -Milliseconds 200
    }

    if (-not (Test-Path -LiteralPath $path)) {
        Log-Line ('update check: no answer in ' + [string]$TimeoutSec + ' seconds')
        $out['why'] = 'no answer'
        $out['line'] = (T-Fmt 'upd.checkNoAnswer' @([string]$TimeoutSec))
        return $out
    }

    $data = $null
    try { $data = ([System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8) | ConvertFrom-Json) } catch { $data = $null }
    try { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue } catch { }

    if ($null -ne $data) {
        try { Merge-WorkerLog $data } catch { }
        try { if ([bool]$data.ok) { Save-UpdateCache $data } } catch { }
        # the header of the main window offers a newer release, so it hears the
        # same answer the card does
        try { Apply-UpdateInfo $data } catch { }
    }

    $res = Get-UpdateCheckResult -Data $data -Current ([string]$ScriptVersion)
    Log-Line ('update check: ' + [string]$res.state + ' - ' + [string]$res.line)
    return $res
}

function Start-UpdateCheck {
    param([switch]$Force, [switch]$CheckOnly)
    $cache = Read-UpdateCache
    if ($cache -and -not $Force) {
        $fresh = $false
        try {
            $when = [datetime]::Parse([string]$cache.checkedAt)
            if (((Get-Date) - $when).TotalHours -lt 24) { $fresh = $true }
        } catch { $fresh = $false }
        if ($fresh) {
            Log-Line 'update check: reusing the result from the last 24 hours'
            Apply-UpdateInfo $cache
            return
        }
    }

    $out = Join-Path $env:TEMP ('drivertool-update-' + [guid]::NewGuid().ToString('N') + '.json')
    $S['UpdateOut'] = $out
    $S['UpdateStart'] = Get-Date
    $launch = Get-WorkerLaunch -Task 'UpdateCheck' -OutPath $out -PicksPath '' -CheckOnly:$CheckOnly
    # only a check he started himself may lead to an install, and only after a
    # second yes; the automatic one is remembered as "look only"
    $S['UpdateAskApply'] = (-not $CheckOnly)

    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = [string]$launch.FileName
        $psi.Arguments = [string]$launch.Arguments
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        foreach ($k in $launch.Env.Keys) { try { $psi.EnvironmentVariables[[string]$k] = [string]$launch.Env[$k] } catch { } }
        $null = [System.Diagnostics.Process]::Start($psi)
    } catch {
        Log-Line ('update check could not start: ' + $_.Exception.Message)
        return
    }

    if ($null -eq $S['UpdateTimer']) {
        $t = New-Object System.Windows.Forms.Timer
        $t.Interval = 1000
        $t.Add_Tick({ On-UpdateTick })
        $S['UpdateTimer'] = $t
    }
    try { $S['UpdateTimer'].Start() } catch { }
}

function Start-UpdateDownload {
    $info = $S['UpdateInfo']
    if ($null -eq $info) { return }

    $zipUrl = [string]$info['zipUrl']
    $sumsUrl = [string]$info['sumsUrl']
    if (-not $zipUrl -or -not $sumsUrl) {
        try { [System.Windows.Forms.MessageBox]::Show((T 'dlg.update.noSums.body'), 'PC Care', 'OK', 'Warning') | Out-Null } catch { }
        return
    }

    $dir = ''
    try { $dir = Join-Path ([string][Environment]::GetFolderPath('UserProfile')) 'Downloads' } catch { $dir = '' }
    if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { $dir = Get-OutDir }

    $name = [string]$info['zipName']
    if (-not $name) { $name = 'driver-tool-update.zip' }
    $zipPath = Join-Path $dir $name
    $sumsPath = Join-Path $dir 'checksums.txt'

    Set-Status (T 'status.updateDownloading')
    try { [System.Windows.Forms.Application]::DoEvents() } catch { }

    try {
        Invoke-WebRequest -Uri $zipUrl -OutFile $zipPath -UseBasicParsing -TimeoutSec 120 -ErrorAction Stop
        Invoke-WebRequest -Uri $sumsUrl -OutFile $sumsPath -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop
    } catch {
        Show-Error 'The update could not be downloaded.' $_
        return
    }

    $want = ''
    try { $want = Get-ChecksumForFile -Lines @(Get-Content -LiteralPath $sumsPath -ErrorAction Stop) -Name $name } catch { $want = '' }

    if (-not $want) {
        try { Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue } catch { }
        Log-Line 'update download: checksums.txt has no line for this file, download deleted'
        try { [System.Windows.Forms.MessageBox]::Show((T-Fmt 'dlg.update.badSums.body' @($name)), 'PC Care', 'OK', 'Warning') | Out-Null } catch { }
        Set-Status (T 'status.updateNoSums')
        return
    }

    $got = ''
    try { $got = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant() } catch { $got = '' }

    if (-not $got -or $got -ne $want) {
        try { Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue } catch { }
        Log-Line ('update download: checksum mismatch (want ' + $want + ', got ' + $got + '), file deleted')
        try { [System.Windows.Forms.MessageBox]::Show((T 'dlg.update.mismatch.body'), 'PC Care', 'OK', 'Error') | Out-Null } catch { }
        Set-Status (T 'status.updateBadSum')
        return
    }

    Log-Line ('update download: verified ' + $name + ' in ' + $dir)
    Set-Status (T-Fmt 'status.updateVerified' @($zipPath))
    $msg = T-Fmt 'dlg.update.body' @($zipPath)
    $ans = 'No'
    try { $ans = ([System.Windows.Forms.MessageBox]::Show($msg, (T 'dlg.update.title'), 'YesNo', 'Information', 'Yes')).ToString() } catch { $ans = 'No' }
    if ($ans -eq 'Yes') { try { Start-Process -FilePath $dir | Out-Null } catch { } }
}

# =====================================================================
# Updating itself.
#
# Nothing is applied until the download has been checked against the
# release checksums.txt, and nothing in the install folder is touched until
# the whole release has been unpacked somewhere else and the program file
# inside it has been checked too. Every failure leaves the install as it
# was. The one moment the install changes is the swap of the program file,
# and that swap is undone if it cannot be finished.
# =====================================================================
function Get-InstallDir {
    $self = Get-SelfPath
    if (-not $self) { return '' }
    $d = ''
    try { $d = Split-Path -Parent $self } catch { $d = '' }
    return [string]$d
}

function Test-FolderWritable {
    param([string]$Dir)
    if (-not $Dir) { return $false }
    if (-not (Test-Path -LiteralPath $Dir)) { return $false }
    $probe = Join-Path $Dir ('.dt-update-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [System.IO.File]::WriteAllText($probe, 'x')
        Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
        return $true
    } catch { return $false }
}

function Get-UpdateStatePath { return (Get-TempFilePath 'drivertool-update.state.json') }

function Test-UpdateBlocked {
    # One attempt per version per six hours. Without this a release that
    # cannot start would be downloaded and applied on every single launch.
    param([string]$Version)
    if (-not $Version) { return $false }
    $p = Get-UpdateStatePath
    if (-not $p -or -not (Test-Path -LiteralPath $p)) { return $false }
    try {
        $raw = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8)
        if (-not $raw -or -not $raw.Trim()) { return $false }
        $st = ($raw | ConvertFrom-Json)
        if ([string]$st.version -ne $Version) { return $false }
        $when = [datetime]::Parse([string]$st.when)
        if (((Get-Date) - $when).TotalHours -lt 6) { return $true }
    } catch { return $false }
    return $false
}

function Save-UpdateAttempt {
    param([string]$Version)
    $p = Get-UpdateStatePath
    if (-not $p) { return }
    try {
        $json = @{ version = [string]$Version; when = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') } | ConvertTo-Json
        [System.IO.File]::WriteAllText($p, $json, (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
}

function New-UpdateStagingDir {
    $t = ''
    try { $t = [string]$env:TEMP } catch { $t = '' }
    if (-not $t) { try { $t = [System.IO.Path]::GetTempPath() } catch { $t = '' } }
    if (-not $t) { return '' }
    $d = Join-Path $t ('drivertool-update-' + [guid]::NewGuid().ToString('N'))
    try {
        $null = New-Item -ItemType Directory -Path $d -Force -ErrorAction Stop
        return $d
    } catch { return '' }
}

function Expand-ReleaseZip {
    # Unpacks into a folder of our own. A single wrapper folder is stripped, so
    # both layouts work: files at the root, or one folder around them.
    param([string]$ZipPath, [string]$ToDir)

    try { Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop } catch { }
    $zip = $null
    try { $zip = [System.IO.Compression.ZipFile]::OpenRead($ZipPath) } catch {
        return ('the zip could not be opened: ' + (Get-OneLine $_.Exception.Message))
    }
    try {
        $names = @()
        foreach ($e in $zip.Entries) { if ([string]$e.FullName) { $names += [string]$e.FullName } }
        if ($names.Count -eq 0) { return 'the zip is empty' }

        $root = ''
        $first = ([string]$names[0] -split '/')[0]
        $all = $true
        foreach ($n in $names) {
            if (-not ($n -eq $first -or $n.StartsWith($first + '/'))) { $all = $false; break }
        }
        if ($all -and $first -and -not $first.Contains('.')) { $root = $first + '/' }

        if (-not (Test-Path -LiteralPath $ToDir)) { $null = New-Item -ItemType Directory -Path $ToDir -Force }
        foreach ($e in $zip.Entries) {
            $rel = [string]$e.FullName
            if (-not $rel) { continue }
            if ($root -and $rel.StartsWith($root)) { $rel = $rel.Substring($root.Length) }
            $rel = $rel -replace '/', '\'
            if (-not $rel) { continue }
            # a zip must never write outside the folder it is unpacked into
            if ($rel.Contains('..') -or $rel.StartsWith('\') -or $rel.Contains(':')) {
                return 'the zip holds a path outside the program folder'
            }
            $target = Join-Path $ToDir $rel
            if ($rel.EndsWith('\')) {
                if (-not (Test-Path -LiteralPath $target)) { $null = New-Item -ItemType Directory -Path $target -Force }
                continue
            }
            $parent = ''
            try { $parent = Split-Path -Parent $target } catch { $parent = '' }
            if ($parent -and -not (Test-Path -LiteralPath $parent)) { $null = New-Item -ItemType Directory -Path $parent -Force }
            try { [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e, $target, $true) } catch {
                return ('a file could not be written: ' + (Get-OneLine $_.Exception.Message))
            }
        }
        return ''
    } finally {
        try { $zip.Dispose() } catch { }
    }
}

function Invoke-UpdateStaging {
    # Runs in the background worker: download, check, unpack, check again.
    # It never touches the install folder.
    param([string]$ZipUrl, [string]$SumsUrl, [string]$ZipName)

    $out = @{ ok = $false; error = ''; zipPath = ''; unpackDir = ''; stagingDir = ''; sumsPath = '' }
    if (-not $ZipUrl -or -not $SumsUrl) { $out.error = 'the release does not publish both the zip and checksums.txt'; return $out }
    if (-not $ZipName) { $ZipName = 'driver-tool-update.zip' }

    $dir = New-UpdateStagingDir
    if (-not $dir) { $out.error = 'a temporary folder could not be made'; return $out }
    $zipPath = Join-Path $dir $ZipName
    $sumsPath = Join-Path $dir 'checksums.txt'

    try {
        Invoke-WebRequest -Uri $ZipUrl -OutFile $zipPath -UseBasicParsing -TimeoutSec 120 -ErrorAction Stop
        Invoke-WebRequest -Uri $SumsUrl -OutFile $sumsPath -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop
    } catch {
        $out.error = 'the download failed: ' + (Get-OneLine $_.Exception.Message)
        try { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue } catch { }
        return $out
    }

    # 1. the zip against the published checksum. No hash, no update.
    $want = ''
    try { $want = Get-ChecksumForFile -Lines @(Get-Content -LiteralPath $sumsPath -ErrorAction Stop) -Name $ZipName } catch { $want = '' }
    if (-not $want) {
        $out.error = 'checksums.txt has no line for ' + $ZipName + ', so nothing is trusted'
        try { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue } catch { }
        return $out
    }
    $got = ''
    try { $got = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant() } catch { $got = '' }
    if (-not $got -or $got -ne $want) {
        $out.error = 'the zip does not match its checksum'
        try { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue } catch { }
        return $out
    }

    # 2. unpack somewhere safe
    $unpack = Join-Path $dir 'unpacked'
    $why = Expand-ReleaseZip -ZipPath $zipPath -ToDir $unpack
    if ($why) {
        $out.error = $why
        try { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue } catch { }
        return $out
    }

    # 3. the program file inside, against its own published checksum when the
    #    release publishes one
    $exePath = Join-Path $unpack 'PCCare.exe'
    if (Test-Path -LiteralPath $exePath) {
        $wantExe = ''
        try { $wantExe = Get-ChecksumForFile -Lines @(Get-Content -LiteralPath $sumsPath) -Name 'PCCare.exe' } catch { $wantExe = '' }
        if ($wantExe) {
            $gotExe = ''
            try { $gotExe = (Get-FileHash -LiteralPath $exePath -Algorithm SHA256).Hash.ToLowerInvariant() } catch { $gotExe = '' }
            if (-not $gotExe -or $gotExe -ne $wantExe) {
                $out.error = 'the program file inside the zip does not match its checksum'
                try { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue } catch { }
                return $out
            }
        }
    }

    # 4. it has to be this program: the same script name as the one running,
    #    or at least a script at the root when a release names it differently
    $scriptName = ''
    try { $scriptName = Split-Path -Leaf (Get-WorkerScript) } catch { $scriptName = '' }
    $found = $false
    if ($scriptName -and (Test-Path -LiteralPath (Join-Path $unpack $scriptName))) { $found = $true }
    if (-not $found) {
        try {
            $any = @(Get-ChildItem -LiteralPath $unpack -Filter '*.ps1' -File -ErrorAction Stop)
            if ($any.Count -gt 0) { $found = $true }
        } catch { $found = $false }
    }
    if (-not $found) {
        $out.error = 'the zip does not contain the program'
        try { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue } catch { }
        return $out
    }

    $out.ok = $true
    $out.zipPath = $zipPath
    $out.sumsPath = $sumsPath
    $out.unpackDir = $unpack
    $out.stagingDir = $dir
    return $out
}

function New-UpdaterScript {
    # A small program in the temporary folder that outlives this one: it waits
    # for this process to exit, copies the unpacked release over the install
    # folder, starts the program again, and removes itself.
    param([string]$StagingDir, [string]$UnpackDir, [string]$InstallDir, [int]$WaitPid, [string]$Target)

    $path = Join-Path $StagingDir 'apply-update.ps1'
    $text = @'
$ErrorActionPreference = 'Continue'
$wait = __WAIT__
$dir = '__DIR__'
$src = '__SRC__'
$target = '__TARGET__'
$log = Join-Path $dir 'PCCare.log'

function Say($t) {
    try { Add-Content -LiteralPath $log -Value ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  [update] ' + $t) } catch { }
}

Say ('waiting for pid ' + $wait + ' to exit')
for ($i = 0; $i -lt 240; $i++) {
    $p = $null
    try { $p = Get-Process -Id $wait -ErrorAction SilentlyContinue } catch { $p = $null }
    if ($null -eq $p) { break }
    Start-Sleep -Milliseconds 250
}
Start-Sleep -Milliseconds 700

$ok = $false
for ($try = 1; $try -le 12; $try++) {
    try {
        $files = Get-ChildItem -LiteralPath $src -Recurse -File -ErrorAction Stop
        foreach ($f in $files) {
            $rel = $f.FullName.Substring($src.Length).TrimStart('\')
            $dest = Join-Path $dir $rel
            $pd = Split-Path -Parent $dest
            if ($pd -and -not (Test-Path -LiteralPath $pd)) { $null = New-Item -ItemType Directory -Path $pd -Force }
            Copy-Item -LiteralPath $f.FullName -Destination $dest -Force -ErrorAction Stop
        }
        $ok = $true
        break
    } catch {
        Say ('copy attempt ' + $try + ' failed: ' + $_.Exception.Message)
        Start-Sleep -Seconds 1
    }
}

if ($ok) {
    Say 'files copied'
    $started = $false
    try { Start-Process -FilePath $target -WorkingDirectory $dir | Out-Null; $started = $true } catch { Say ('start failed: ' + $_.Exception.Message) }
    if (-not $started) {
        $cmd = Join-Path $dir 'PC Care.cmd'
        try { Start-Process -FilePath $cmd -WorkingDirectory $dir | Out-Null; $started = $true } catch { Say ('cmd start failed: ' + $_.Exception.Message) }
    }
    if (-not $started) {
        try {
            $note = Join-Path ([Environment]::GetFolderPath('Desktop')) 'driver-tool-update.txt'
            [System.IO.File]::WriteAllText($note, 'PC Care was updated, but it could not open by itself.' + "`r`n" + 'Open the folder below and start it there.' + "`r`n`r`n" + $dir)
        } catch { }
        Say 'the program could not be started after the update'
    }
} else {
    Say 'the update could not be copied; the install folder was left as it was'
}

try { Remove-Item -LiteralPath $src -Recurse -Force -ErrorAction SilentlyContinue } catch { }
try { Remove-Item -LiteralPath $PSCommandPath -Force -ErrorAction SilentlyContinue } catch { }
'@
    $text = $text.Replace('__WAIT__', [string]$WaitPid)
    $text = $text.Replace('__DIR__', $InstallDir)
    $text = $text.Replace('__SRC__', $UnpackDir)
    $text = $text.Replace('__TARGET__', $Target)
    try {
        [System.IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding($true)))
        return $path
    } catch { return '' }
}

function Remove-StaleUpdateFiles {
    # The first thing a new run does: clean up after an update that already
    # happened, so a leftover file never sits next to the program.
    $dir = Get-InstallDir
    if ($dir) {
        foreach ($n in @('PCCare.old.exe')) {
            $p = Join-Path $dir $n
            try { if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue; Log-Line ('update: removed the copy from the last update: ' + $n) } } catch { }
        }
    }
    $t = ''
    try { $t = [string]$env:TEMP } catch { $t = '' }
    if ($t) {
        try {
            foreach ($d in @(Get-ChildItem -LiteralPath $t -Directory -Filter 'drivertool-update-*' -ErrorAction SilentlyContinue)) {
                $age = 0.0
                try { $age = ((Get-Date) - $d.LastWriteTime).TotalHours } catch { $age = 0 }
                if ($age -gt 2) { Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction SilentlyContinue }
            }
        } catch { }
    }
}

function Start-SelfUpdate {
    # Called on the window thread once the worker has said the release is
    # verified. Returns $true when the program should close and let the
    # updater finish, $false when nothing was changed.
    param($Data)

    if ($null -eq $Data) { return $false }
    $verified = $false
    try { $verified = [bool]$Data.verified } catch { $verified = $false }
    if (-not $verified) { return $false }

    $unpack = ''
    try { $unpack = [string]$Data.unpackDir } catch { $unpack = '' }
    if (-not $unpack -or -not (Test-Path -LiteralPath $unpack)) {
        Log-Line 'update: the unpacked release is gone, nothing applied'
        return $false
    }

    $dir = Get-InstallDir
    if (-not $dir) {
        Log-Line 'update: the install folder is not known, nothing applied'
        Set-Status (T 'status.updateFailed')
        return $false
    }
    if (-not (Test-FolderWritable $dir)) {
        Log-Line ('update: the install folder cannot be written to: ' + $dir)
        Set-Status (T 'status.updateNoWrite')
        return $false
    }

    $version = ''
    try { $version = [string]$Data.latest } catch { $version = '' }

    # ---- the program file itself, before anything else is touched
    $self = Get-SelfPath
    $isExe = ($self -like '*.exe')
    $newExe = Join-Path $unpack 'PCCare.exe'
    if ($isExe -and (Test-Path -LiteralPath $newExe)) {
        $old = Join-Path $dir 'PCCare.old.exe'
        try { if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force -ErrorAction Stop } } catch { }
        $renamed = $false
        try {
            Move-Item -LiteralPath $self -Destination $old -Force -ErrorAction Stop
            $renamed = $true
        } catch {
            Log-Line ('update: the running program could not be renamed: ' + (Get-OneLine $_.Exception.Message))
        }
        if ($renamed) {
            try {
                Move-Item -LiteralPath $newExe -Destination $self -Force -ErrorAction Stop
                Log-Line 'update: the new program file is in place'
            } catch {
                # put the old one back before doing anything else
                try { Move-Item -LiteralPath $old -Destination $self -Force -ErrorAction Stop } catch { }
                Log-Line ('update: the new program file could not be put in place, the old one was restored: ' + (Get-OneLine $_.Exception.Message))
                Set-Status (T 'status.updateFailed')
                return $false
            }
        }
    }

    $target = Join-Path $dir 'PCCare.exe'
    if (-not (Test-Path -LiteralPath $target)) { $target = Join-Path $dir 'PC Care.cmd' }

    $staging = ''
    try { $staging = [string]$Data.stagingDir } catch { $staging = '' }
    if (-not $staging) { try { $staging = Split-Path -Parent $unpack } catch { $staging = '' } }

    $script = New-UpdaterScript -StagingDir $staging -UnpackDir $unpack -InstallDir $dir -WaitPid $PID -Target $target
    if (-not $script) {
        Log-Line 'update: the updater could not be written, nothing else was changed'
        Set-Status (T 'status.updateFailed')
        return $false
    }

    Save-UpdateAttempt $version
    Log-Line ('update: applying ' + $version + ' into ' + $dir)

    try {
        Set-Status (T-Fmt 'status.updateApplying' @($version))
        try { [System.Windows.Forms.Application]::DoEvents() } catch { }
        Start-Sleep -Milliseconds 600
        Start-Process -FilePath 'powershell.exe' -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $script + '"') | Out-Null
        return $true
    } catch {
        Log-Line ('update: the updater could not be started: ' + (Get-OneLine $_.Exception.Message))
        Set-Status (T 'status.updateFailed')
        return $false
    }
}

function Get-DeviceFixContext {
    param($Device)

    $id = ''
    try { $id = [string]$Device.InstanceId } catch { }
    $st = Get-DeviceState -InstanceId $id
    if (-not $st['Name']) { $st['Name'] = [string]$Device.Name }
    if (-not $st['Class']) { $st['Class'] = [string]$Device.Class }
    if (-not $st['Status']) { $st['Status'] = [string]$Device.Status }

    $family = Get-ProblemFamily -Name ([string]$st['ProblemName']) -Code $st['Code'] -HasDriver ([bool]$st['HasDriver']) -Disabled ([bool]$st['Disabled']) -Status ([string]$st['Status'])
    $st['Family'] = $family
    $st['Meaning'] = Get-FamilyMeaning $family
    $st['Risky'] = Test-RiskyDevice ([string]$st['Class'])

    $wu = $null
    try {
        foreach ($u in $S['Updates']) {
            if ([string]$u.DeviceName -eq [string]$Device.Name) { $wu = $u; break }
        }
    } catch { }
    if ($null -eq $wu) {
        $hw = ''
        try { $hw = ([string]$Device.HardwareId).ToUpperInvariant() } catch { }
        if ($hw) {
            try {
                foreach ($u in $S['Updates']) {
                    $uhw = [string]$u.HardwareId
                    if (-not $uhw) { continue }
                    foreach ($part in ($uhw -split ';')) {
                        $q = ([string]$part).Trim().ToUpperInvariant()
                        if ($q -and $hw.Contains($q)) { $wu = $u; break }
                    }
                    if ($wu) { break }
                }
            } catch { }
        }
    }

    $store = $null
    if ($family -eq 'missing-driver' -or $family -eq 'failed-start') {
        try { $store = Find-StoreDriver -HardwareId ([string]$Device.HardwareId) -CurrentVersion ([string]$st['Version']) } catch { $store = $null }
    }

    $plan = Get-FixPlan -Device $Device -State $st -WuUpdate $wu -StoreDriver $store

    return @{ State = $st; Wu = $wu; Store = $store; Plan = $plan; Device = $Device }
}

function Invoke-ElevatedFix {
    param($Payload)

    $pick = Join-Path $env:TEMP ('drivertool-fix-' + [guid]::NewGuid().ToString('N') + '.json')
    $out = Join-Path $env:TEMP ('drivertool-fixout-' + [guid]::NewGuid().ToString('N') + '.json')

    try {
        $json = $Payload | ConvertTo-Json -Depth 6
        [System.IO.File]::WriteAllText($pick, $json, (New-Object System.Text.UTF8Encoding($false)))
    } catch {
        return @{ ok = $false; detail = (T-Fmt 'fix.errPrepare' @([string]$_.Exception.Message)); results = @() }
    }

    $launch = Get-WorkerLaunch -Task 'DeviceFix' -OutPath $out -PicksPath $pick

    $needElevation = $true
    if (Test-Admin) { $needElevation = $false }

    try {
        if ($launch.IsExe) {
            if ($needElevation) {
                Start-Process -FilePath $launch.FileName -ArgumentList ([string]$launch.Arguments) -Verb RunAs -WindowStyle Hidden | Out-Null
            } else {
                Start-Process -FilePath $launch.FileName -ArgumentList ([string]$launch.Arguments) -WindowStyle Hidden | Out-Null
            }
        } else {
            if ($needElevation) {
                Start-Process -FilePath 'powershell.exe' -ArgumentList ([string]$launch.Arguments) -Verb RunAs -WindowStyle Hidden | Out-Null
            } else {
                Start-Process -FilePath 'powershell.exe' -ArgumentList ([string]$launch.Arguments) -WindowStyle Hidden | Out-Null
            }
        }
    } catch {
        $code = 0
        try { $code = [int]$_.Exception.NativeErrorCode } catch { $code = 0 }
        $why = (T 'fix.errRefused')
        if ($code -ne 1223) { $why = (T-Fmt 'fix.errStart' @([string]$_.Exception.Message)) }
        Log-Line ('device fix: ' + $why)
        return @{ ok = $false; detail = $why; results = @() }
    }

    # -Wait is not reliable when Windows shows the permission prompt, so the
    # result file itself is the signal that the step is over.
    $waited = 0
    while ($waited -lt 180) {
        $there = $false
        try { $there = Test-Path -LiteralPath $out } catch { $there = $false }
        if ($there) { break }
        Start-Sleep -Milliseconds 500
        $waited = $waited + 1
        try { [System.Windows.Forms.Application]::DoEvents() } catch { }
    }

    $data = $null
    try {
        if (Test-Path -LiteralPath $out) {
            $raw = [System.IO.File]::ReadAllText($out, [System.Text.Encoding]::UTF8)
            $data = $raw | ConvertFrom-Json
        }
    } catch { $data = $null }
    try { Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue } catch { }
    try { Remove-Item -LiteralPath $pick -Force -ErrorAction SilentlyContinue } catch { }

    if ($null -eq $data) {
        return @{ ok = $false; detail = (T 'fix.errNoResult'); results = @() }
    }

    Merge-WorkerLog $data
    $res = @()
    if ($data.results) { $res = @($data.results) }
    $ok = [bool]$data.ok
    $detail = ''
    if ($res.Count -gt 0) { $detail = [string]$res[0].detail }
    if (-not $ok -and $data.error) { $detail = [string]$data.error }
    return @{ ok = $ok; detail = $detail; results = $res }
}

function Show-FixPanel {
    param($Device)

    $ctx = Get-DeviceFixContext $Device
    $st = $ctx.State

    $f = New-Object System.Windows.Forms.Form
    $f.Text = (T 'fix.title')
    $f.ClientSize = New-Object System.Drawing.Size(640, 430)
    $f.StartPosition = 'CenterParent'
    $f.FormBorderStyle = 'FixedDialog'
    $f.MaximizeBox = $false
    $f.MinimizeBox = $false
    $f.ShowInTaskbar = $false
    $f.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $f.BackColor = [System.Drawing.Color]::FromArgb(244, 246, 248)

    $lName = New-Object System.Windows.Forms.Label
    $lName.Text = [string]$st['Name']
    $lName.Font = New-Object System.Drawing.Font('Segoe UI', 12, [System.Drawing.FontStyle]::Bold)
    $lName.Location = New-Object System.Drawing.Point(16, 14)
    $lName.Size = New-Object System.Drawing.Size(608, 26)
    $f.Controls.Add($lName)

    $lCode = New-Object System.Windows.Forms.Label
    $codeText = [string]$st['Class'] + '   ' + (T 'fix.statusWord') + ' ' + (Get-StatusText ([string]$st['Status']))
    if ($st['CodeText']) { $codeText = $codeText + '   ' + [string]$st['CodeText'] }
    $lCode.Text = $codeText
    $lCode.Location = New-Object System.Drawing.Point(18, 42)
    $lCode.Size = New-Object System.Drawing.Size(604, 20)
    $lCode.ForeColor = [System.Drawing.Color]::FromArgb(71, 85, 105)
    $f.Controls.Add($lCode)

    $lMeaning = New-Object System.Windows.Forms.Label
    $lMeaning.Text = [string]$st['Meaning']
    $lMeaning.Location = New-Object System.Drawing.Point(18, 66)
    $lMeaning.Size = New-Object System.Drawing.Size(604, 34)
    $f.Controls.Add($lMeaning)

    $box = New-Object System.Windows.Forms.TextBox
    $box.Multiline = $true
    $box.ReadOnly = $true
    $box.ScrollBars = 'Vertical'
    $box.Location = New-Object System.Drawing.Point(18, 104)
    $box.Size = New-Object System.Drawing.Size(604, 120)
    $box.BackColor = [System.Drawing.Color]::White
    $f.Controls.Add($box)

    $lStep = New-Object System.Windows.Forms.Label
    $lStep.Location = New-Object System.Drawing.Point(18, 236)
    $lStep.Size = New-Object System.Drawing.Size(604, 22)
    $lStep.Font = New-Object System.Drawing.Font('Segoe UI', 10, [System.Drawing.FontStyle]::Bold)
    $f.Controls.Add($lStep)

    $lWhy = New-Object System.Windows.Forms.Label
    $lWhy.Location = New-Object System.Drawing.Point(18, 260)
    $lWhy.Size = New-Object System.Drawing.Size(604, 34)
    $lWhy.ForeColor = [System.Drawing.Color]::FromArgb(71, 85, 105)
    $f.Controls.Add($lWhy)

    $lResult = New-Object System.Windows.Forms.Label
    $lResult.Location = New-Object System.Drawing.Point(18, 298)
    $lResult.Size = New-Object System.Drawing.Size(604, 40)
    $f.Controls.Add($lResult)

    $bStep = New-Object System.Windows.Forms.Button
    $bStep.Location = New-Object System.Drawing.Point(18, 348)
    $bStep.Size = New-Object System.Drawing.Size(260, 30)
    $bStep.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
    $bStep.ForeColor = [System.Drawing.Color]::White
    $bStep.FlatStyle = 'Flat'
    $bStep.FlatAppearance.BorderSize = 0
    $f.Controls.Add($bStep)

    $bSkip = New-Object System.Windows.Forms.Button
    $bSkip.Text = (T 'fix.skip')
    $bSkip.Location = New-Object System.Drawing.Point(288, 348)
    $bSkip.Size = New-Object System.Drawing.Size(120, 30)
    $f.Controls.Add($bSkip)

    $bPage = New-Object System.Windows.Forms.Button
    $bPage.Text = (T 'fix.page')
    $bPage.Location = New-Object System.Drawing.Point(416, 348)
    $bPage.Size = New-Object System.Drawing.Size(100, 30)
    $f.Controls.Add($bPage)

    $bClose = New-Object System.Windows.Forms.Button
    $bClose.Text = (T 'btn.close')
    $bClose.Location = New-Object System.Drawing.Point(524, 348)
    $bClose.Size = New-Object System.Drawing.Size(98, 30)
    $f.Controls.Add($bClose)

    $script:FixCtx = $ctx
    $script:FixStep = 0
    $script:FixTried = New-Object System.Collections.ArrayList

    $renderEvidence = {
        $c = $script:FixCtx
        $s = $c.State
        $lines = New-Object System.Collections.ArrayList
        if ([bool]$s['HasDriver']) {
            $drv = (T-Fmt 'fix.evBound' @(([string]$s['Provider'] + ' ' + [string]$s['Version']).Trim()))
            if ($s['Date']) { $drv = $drv + ' (' + [string]$s['Date'] + ')' }
            if ($s['Inf']) { $drv = $drv + ', ' + [string]$s['Inf'] }
            $null = $lines.Add($drv)
        } else {
            $null = $lines.Add((T 'fix.evNone'))
        }
        if ($c.Wu) { $null = $lines.Add((T-Fmt 'fix.evWu' @([string]$c.Wu.Title, [string]$c.Wu.Version))) }
        else { $null = $lines.Add((T 'fix.evWuNone')) }
        if ($c.Store) { $null = $lines.Add((T-Fmt 'fix.evStore' @([string]$c.Store['Version'], [string]$c.Store['Inf']))) }
        if ([bool]$s['Disabled']) { $null = $lines.Add((T 'fix.evOff')) }
        if ([bool]$s['Risky']) { $null = $lines.Add((T 'fix.evRisky')) }
        $box.Text = ($lines -join "`r`n")
    }

    $renderStep = {
        $c = $script:FixCtx
        $plan = $c.Plan
        & $renderEvidence
        if ($script:FixStep -ge $plan.Count) {
            $lStep.Text = (T 'fix.noSafeStep')
            $lWhy.Text = (T 'fix.noSafeWhy')
            $bStep.Enabled = $false
            $bStep.Text = (T 'fix.nothingMore')
            $bSkip.Enabled = $false
            return
        }
        $s = $plan[$script:FixStep]
        $lStep.Text = (T-Fmt 'fix.stepOf' @([string]($script:FixStep + 1), [string]$plan.Count, [string]$s.Label))
        $lWhy.Text = [string]$s.Why
        $bStep.Text = [string]$s.Label
        $bStep.Enabled = $true
        $bSkip.Enabled = ($plan.Count -gt 1)
        if ($s.Action -eq 'none') {
            $bStep.Text = (T 'fix.nothingToRun')
            $bStep.Enabled = $false
            $bSkip.Enabled = $false
        }
    }

    $runStep = {
        $c = $script:FixCtx
        $plan = $c.Plan
        if ($script:FixStep -ge $plan.Count) { return }
        $s = $plan[$script:FixStep]
        $d = $c.Device
        $before = [string]$c.State['CodeText']

        if ($s.Action -eq 'none') {
            $lResult.Text = (T 'fix.nothingRun')
            $bStep.Enabled = $false
            return
        }

        if ($s.Action -eq 'wuinstall') {
            $target = $c.Wu
            if ($target) {
                foreach ($it in $lvUpdates.Items) {
                    if ([string]$it.Tag.Title -eq [string]$target.Title) {
                        $it.Checked = $true
                        $it.Selected = $true
                        try { $it.EnsureVisible() } catch { }
                    }
                }
                $lResult.Text = (T 'fix.ticked')
                Log-Line ('device fix: Windows Update driver chosen for ' + [string]$c.State['Name'])
            } else {
                $lResult.Text = (T 'fix.goneFromList')
            }
            $bStep.Enabled = $false
            return
        }

        if ([bool]$c.State['Risky']) {
            $ask = T-Fmt 'fix.riskyAsk' @([string]$c.State['Class'], [string]$s.Label)
            $ans = 'No'
            try { $ans = ([System.Windows.Forms.MessageBox]::Show($ask, (T 'dlg.risky.title'), 'YesNo', 'Warning', 'No')).ToString() } catch { $ans = 'No' }
            if ($ans -ne 'Yes') { return }
        }

        $bStep.Enabled = $false
        $bSkip.Enabled = $false
        $lResult.Text = (T 'fix.working')
        try { [System.Windows.Forms.Application]::DoEvents() } catch { }

        $payload = @{ action = [string]$s.Action; instanceId = [string]$d.InstanceId; infPath = '' }
        if ($s.Action -eq 'storeinstall' -and $c.Store) { $payload['infPath'] = [string]$c.Store['Path'] }

        $r = Invoke-ElevatedFix $payload
        $null = $script:FixTried.Add(@{ action = [string]$s.Action; ok = [bool]$r.ok; detail = [string]$r.detail })

        $after = Get-DeviceState -InstanceId ([string]$d.InstanceId)
        $afterText = [string]$after['CodeText']
        if (-not $afterText) { $afterText = (T 'fix.noCode') }

        $entry = @{
            device = [string]$c.State['Name']
            class  = [string]$c.State['Class']
            before = $before
            action = [string]$s.Label
            result = $(if ([bool]$r.ok) { (T 'fix.resultRan') } else { (T-Fmt 'fix.resultFailed' @([string]$r.detail)) })
            after  = $afterText
        }
        try { $null = $S['FixAttempts'].Add($entry) } catch { }

        if ($after['Code'] -le 0 -and ([string]$after['Status'] -eq 'OK' -or [string]$after['Status'] -eq 'Unknown')) {
            $lResult.Text = (T-Fmt 'fix.doneArrow' @($before, $afterText))
            $lStep.Text = (T 'fix.fixed')
            $lWhy.Text = (T 'fix.fixedWhy')
            $bStep.Text = (T 'btn.close')
            $bStep.Enabled = $true
            $bStep.Tag = 'close'
            Log-Line ('device fix: ' + [string]$c.State['Name'] + ' fixed, ' + $before + ' -> ' + $afterText)
            try { $S['Devices'] = Get-Inventory; Fill-DeviceList } catch { }
            return
        }

        $msg = (T 'fix.stepRan')
        if (-not [bool]$r.ok) { $msg = (T-Fmt 'fix.stepFailed' @([string]$r.detail)) }
        $lResult.Text = (T-Fmt 'fix.nowIs' @($msg, $afterText))
        Log-Line ('device fix: ' + [string]$c.State['Name'] + ' ' + [string]$s.Action + ' -> ' + $afterText)
        $script:FixStep = $script:FixStep + 1
        $script:FixCtx.State = $after
        & $renderStep
        if ($script:FixStep -ge $plan.Count) {
            $lResult.Text = $lResult.Text + (T 'fix.noSafeLeft')
        }
    }

    $bStep.Add_Click({
        try {
            if ([string]$bStep.Tag -eq 'close') { $f.Close(); return }
            & $runStep
        } catch { Show-Error (T 'err.fixStep') $_ }
    })

    $bSkip.Add_Click({
        try {
            $script:FixStep = $script:FixStep + 1
            & $renderStep
        } catch { }
    })

    $bPage.Add_Click({
        try { Open-DevicePage -Device $Device } catch { }
    })

    $bClose.Add_Click({ try { $f.Close() } catch { } })

    $f.Add_Shown({
        try { & $renderStep } catch { }
    })

    try { $null = $f.ShowDialog($form) } catch { Show-Error (T 'err.fixPanel') $_ }
    try { $f.Dispose() } catch { }
}

function Fix-SelectedDevice {
    $it = $null
    try { if ($lvDevices.SelectedItems.Count -gt 0) { $it = $lvDevices.SelectedItems[0] } } catch { $it = $null }
    if ($null -eq $it) {
        try { [System.Windows.Forms.MessageBox]::Show((T 'dlg.pickDevice'), 'PC Care', 'OK', 'Information') | Out-Null } catch { }
        return
    }
    Show-FixPanel -Device $it.Tag
}

function Start-DriverUndo {
    # One press, one question, then Windows' own pnputil on a file that is
    # already on this disk. Nothing runs until the question is answered yes, and
    # the result is read from the device afterwards rather than from the exit code.
    if ($S['Busy']) {
        Set-Ready (T 'dlg.stillWorking')
        return
    }
    $plan = Get-UndoPlan
    if (-not $plan.ok) {
        Log-Line ('undo: refused, ' + [string]$plan.kind + '. ' + [string]$plan.line)
        Set-Ready ([string]$plan.line)
        try { [System.Windows.Forms.MessageBox]::Show([string]$plan.line, (T 'undo.confirmTitle'), 'OK', 'Information') | Out-Null } catch { }
        return
    }
    $body = (T-Fmt 'undo.confirmBody' @([string]$plan.device, [string]$plan.was, [string]$plan.folder))
    $ans = 'No'
    try { $ans = ([System.Windows.Forms.MessageBox]::Show($body, (T 'undo.confirmTitle'), 'YesNo', 'Question', 'No')).ToString() } catch { $ans = 'No' }
    Log-Line ('undo: the question was answered ' + $ans)
    if ($ans -ne 'Yes') { return }

    Set-Working (T 'undo.running')
    try { [System.Windows.Forms.Application]::DoEvents() } catch { }
    $pnputil = ''
    try { $pnputil = Join-Path $env:SystemRoot 'System32\pnputil.exe' } catch { $pnputil = '' }
    $out = ''
    $code = -1
    try {
        if (-not $pnputil -or -not (Test-Path -LiteralPath $pnputil)) { throw (New-Object System.Exception('pnputil.exe was not found in the Windows folder')) }
        Log-Line ('undo: pnputil /add-driver "' + [string]$plan.inf + '" /install')
        $out = (& $pnputil /add-driver ([string]$plan.inf) /install 2>&1 | Out-String)
        $code = [int]$LASTEXITCODE
    } catch {
        $out = [string]$_.Exception.Message
        $code = -1
    }
    foreach ($l in ($out -split "`r?`n")) { if ($l.Trim()) { Log-Line ('pnputil: ' + $l.Trim()) } }
    Log-Line ('undo: pnputil exit code ' + [string]$code)

    # the device says whether it went back, not the exit code
    $S['Devices'] = Get-Inventory
    Update-DeviceScreen
    $now = ''
    foreach ($d in @($S['Devices'])) {
        if ([string]$plan.instance -and [string]$d.InstanceId -eq [string]$plan.instance) { $now = [string]$d.Version; break }
    }
    if ($code -ne 0) {
        Set-Ready (T-Fmt 'undo.failed' @((Get-OneLine $out)))
        Log-Line 'undo: failed'
        return
    }
    if ($plan.was -and $now -and $now -ne $plan.was) {
        Set-Ready (T-Fmt 'undo.notBack' @([string]$plan.device, $now))
        Log-Line ('undo: pnputil said ok but the device is on ' + $now + ', not ' + [string]$plan.was)
        return
    }
    Set-Ready (T-Fmt 'undo.done' @([string]$plan.device, $now))
    Log-Line ('undo: done, ' + [string]$plan.device + ' is on ' + $now)
    # the line is spent, and the button goes with it
    Remove-LastInstallEntry
    Update-UndoButton
}

function Start-BulkFix {
    if ($S['Busy']) { return }

    $items = New-Object System.Collections.ArrayList
    $names = New-Object System.Collections.ArrayList
    $skipped = 0
    $offPurpose = 0
    $notThere = 0

    foreach ($d in $S['Devices']) {
        if (-not $d.Status -or [string]$d.Status -eq 'OK') { continue }
        if (Test-RiskyDevice ([string]$d.Class)) { $skipped = $skipped + 1; continue }
        # A device he turned off on purpose is not broken, and a device that is
        # not connected cannot be fixed from here. Neither is touched, and both
        # are counted out loud rather than silently left out.
        $kind = 'unknown'
        try { $kind = (Get-DeviceAttention -Status ([string]$d.Status) -Problem $d.Problem) } catch { $kind = 'unknown' }
        if ($kind -eq 'off') { $offPurpose = $offPurpose + 1; continue }
        $ctx = $null
        try { $ctx = Get-DeviceFixContext $d } catch { $ctx = $null }
        if ($null -eq $ctx) { continue }
        $fam = ''
        try { $fam = [string]$ctx.State['Family'] } catch { $fam = '' }
        if ($fam -eq 'hardware') { $notThere = $notThere + 1; continue }
        $first = $null
        foreach ($s in $ctx.Plan) {
            if ($s.Action -eq 'restart' -or $s.Action -eq 'enable' -or $s.Action -eq 'scan') { $first = $s; break }
        }
        if ($null -eq $first) { continue }
        $null = $items.Add(@{ action = [string]$first.Action; instanceId = [string]$d.InstanceId; infPath = '' })
        $null = $names.Add(([string]$d.Name + '  ->  ' + [string]$first.Label))
    }

    if ($items.Count -eq 0) {
        $m = (T 'bulk.none')
        if ($offPurpose -gt 0) { $m = $m + "`r`n`r`n" + (T-Fmt 'bulk.offPurpose' @([string]$offPurpose)) }
        if ($notThere -gt 0) { $m = $m + "`r`n`r`n" + (T-Fmt 'bulk.notThere' @([string]$notThere)) }
        if ($skipped -gt 0) { $m = $m + "`r`n`r`n" + (T-Fmt 'bulk.noneSkipped' @([string]$skipped)) }
        try { [System.Windows.Forms.MessageBox]::Show($m, (T 'dlg.fixAll.title'), 'OK', 'Information') | Out-Null } catch { }
        return
    }

    $msg = (T-Fmt 'bulk.ask' @([string]$items.Count)) + "`r`n`r`n" + ($names -join "`r`n") + "`r`n`r`n"
    if ($offPurpose -gt 0) { $msg = $msg + (T-Fmt 'bulk.offPurpose' @([string]$offPurpose)) + "`r`n`r`n" }
    if ($notThere -gt 0) { $msg = $msg + (T-Fmt 'bulk.notThere' @([string]$notThere)) + "`r`n`r`n" }
    if ($skipped -gt 0) { $msg = $msg + (T-Fmt 'bulk.skipped' @([string]$skipped)) + "`r`n`r`n" }
    $msg = $msg + (T 'bulk.safety')
    $ans = 'No'
    try { $ans = ([System.Windows.Forms.MessageBox]::Show($msg, (T 'dlg.fixAllSafe.title'), 'YesNo', 'Question', 'No')).ToString() } catch { $ans = 'No' }
    if ($ans -ne 'Yes') { return }

    Set-Working (T-Fmt 'status.bulkWorking' @([string]$items.Count))
    try { [System.Windows.Forms.Application]::DoEvents() } catch { }

    $r = Invoke-ElevatedFix @{ items = @($items) }

    $S['Devices'] = Get-Inventory
    Fill-DeviceList
    Set-Ready (T 'status.bulkDone')

    $fixed = 0
    $still = 0
    foreach ($d in $S['Devices']) {
        $k = 'unknown'
        try { $k = (Get-DeviceAttention -Status ([string]$d.Status) -Problem $d.Problem) } catch { $k = 'unknown' }
        # the same rule as the headline: a device that is off, or that Windows
        # will not report on, is not counted as a problem here either
        if ($k -eq 'problem') { $still = $still + 1 }
    }
    $before = 0
    foreach ($d in $S['Before']) {
        $k0 = 'unknown'
        try { $k0 = (Get-DeviceAttention -Status ([string]$d.Status) -Problem $d.Problem) } catch { $k0 = 'unknown' }
        if ($k0 -eq 'problem') { $before = $before + 1 }
    }

    $summary = (T-Fmt 'bulk.summary' @([string]$items.Count))
    if ([bool]$r.ok) { $summary = $summary + (T 'bulk.allOk') } else { $summary = $summary + (T-Fmt 'bulk.someBad' @([string]$r.detail)) }
    $summary = $summary + (T-Fmt 'bulk.still' @([string]$still))
    try { [System.Windows.Forms.MessageBox]::Show($summary, (T 'dlg.fixAll.title'), 'OK', 'Information') | Out-Null } catch { }
}

function Open-DevicePage {
    param($Device = $null)

    $d = $Device
    if ($null -eq $d) {
        $it = $null
        try { if ($lvDevices.SelectedItems.Count -gt 0) { $it = $lvDevices.SelectedItems[0] } } catch { $it = $null }
        if ($null -eq $it) {
            try { [System.Windows.Forms.MessageBox]::Show((T 'dlg.pickDevice'), 'PC Care', 'OK', 'Information') | Out-Null } catch { }
            return
        }
        $d = $it.Tag
    }
    $url = ''
    try { $url = [string]$d.VendorUrl } catch { }
    if ($url) {
        Log-Line ('open: vendor page for ' + [string]$d.Name + ' -> ' + $url)
        try { Start-Process -FilePath $url | Out-Null } catch { Show-Error (T 'err.openBrowser') $_ }
        return
    }

    $sys = $S['Sys']
    $oem = $null
    if ($sys) { $oem = Get-OemSupport ([string]$sys.Maker) }
    $msg = [string]$d.Name + "`r`n`r`n"
    if ($d.Vendor) { $msg = $msg + (T-Fmt 'page.vendor' @([string]$d.Vendor)) + "`r`n" }
    $msg = $msg + (T 'page.makerOnly') + "`r`n`r`n"
    if ($sys) {
        $msg = $msg + (T-Fmt 'page.model' @((([string]$sys.Maker + ' ' + [string]$sys.ModelExact).Trim()))) + "`r`n"
        if ($sys.Serial) { $msg = $msg + (T-Fmt 'page.serial' @([string]$sys.Serial)) + "`r`n" }
    }
    if ($oem) {
        $msg = $msg + "`r`n" + (T-Fmt 'page.openOem' @([string]$oem.Name))
        $ans = 'No'
        try { $ans = ([System.Windows.Forms.MessageBox]::Show($msg, (T 'dlg.driverPage.title'), 'YesNo', 'Information', 'Yes')).ToString() } catch { $ans = 'No' }
        if ($ans -eq 'Yes') {
            Log-Line ('open: maker page for ' + [string]$d.Name + ' -> ' + $oem.Url)
            try { Start-Process -FilePath $oem.Url | Out-Null } catch { Show-Error (T 'err.openBrowser') $_ }
        }
    } else {
        try { [System.Windows.Forms.MessageBox]::Show($msg, (T 'dlg.driverPage.title'), 'OK', 'Information') | Out-Null } catch { }
    }
}

function Show-Log {
    $p = [string]$script:LogPath
    if (-not $p) {
        try { [System.Windows.Forms.MessageBox]::Show((T 'status.logMissing'), 'PC Care', 'OK', 'Warning') | Out-Null } catch { }
        return
    }
    if (-not (Test-Path -LiteralPath $p)) { Write-LogFile 'log opened from the window' }
    try {
        Start-Process -FilePath $p | Out-Null
    } catch {
        try { Start-Process -FilePath 'notepad.exe' -ArgumentList ('"' + $p + '"') | Out-Null } catch {
            try { [System.Windows.Forms.MessageBox]::Show(((T 'status.logHere') + "`r`n" + $p), 'PC Care', 'OK', 'Information') | Out-Null } catch { }
        }
    }
    Set-Status (T-Fmt 'status.logFile' @($p))
}

function On-Report {
    if ($S['Busy']) { return }
    try {
        $path = Write-Reports -State $S -OutDir $S['OutDir'] -Stamp $S['Stamp'] -OpenReport
        if ($path) { Set-Status (T-Fmt 'status.report' @($path)) }
    } catch {
        Show-Error (T 'err.couldNotWriteReport') $_
    }
}

# ------------------------------------------------------------------ wiring
$btnStop.Add_Click({
    try { Stop-Scan } catch { Show-Error 'Could not stop the scan.' $_ }
})

$btnDownload.Add_Click({
    try {
        Log-Line 'update: download pressed'
        $ready = $null
        try { $ready = $S['UpdateVerified'] } catch { $ready = $null }
        if ($ready) {
            # it was downloaded and checked a moment ago and he said not yet;
            # asking again costs one press and nothing comes down twice
            Invoke-UpdateApplyAsk $ready
        } else {
            Start-UpdateCheck -Force
        }
    } catch { Show-Error 'The update could not be downloaded.' $_ }
})

$btnScan.Add_Click({
    try {
        if ($S['Busy']) { return }
        Start-Search
    } catch { Show-Error 'Scan failed.' $_ }
})

$btnInstall.Add_MouseDown({
    try { Log-Line ('install: mouse down on the button, enabled=' + [string]$btnInstall.Enabled) } catch { }
})

$btnInstall.Add_Click({
    try {
        # the first thing a press does is say that it was felt, in the log and on
        # the screen, so a dead button can never look like a dead program
        $ticked = 0
        foreach ($it in $lvUpdates.Items) { if ($it.Checked) { $ticked = $ticked + 1 } }
        Log-Line ('install: button pressed, ' + [string]$ticked + ' ticked, busy=' + [string]$S['Busy'])
        Set-Status (T-Fmt 'install.pressed' @([string]$ticked))
        Start-Install
    } catch { Show-Error 'Install failed.' $_ }
})

$btnAll.Add_Click({
    try {
        if ($S['Busy']) { return }
        $anyUnchecked = $false
        foreach ($it in $lvUpdates.Items) {
            if (-not $it.Checked) { $anyUnchecked = $true; break }
        }
        foreach ($it in $lvUpdates.Items) { $it.Checked = $anyUnchecked }
        if ($anyUnchecked) { $btnAll.Text = (T 'btn.clearAll') } else { $btnAll.Text = (T 'btn.selectAll') }
        Update-InstallButton
    } catch { }
})

$btnLog.Add_Click({
    try { Show-Log } catch { Show-Error 'Could not open the log.' $_ }
})

$btnReport.Add_Click({
    try { On-Report } catch { Show-Error 'Could not open the report.' $_ }
})

$btnBackup.Add_Click({
    try { Start-Backup } catch { Show-Error 'The backup could not start.' $_ }
})

$btnFixAll.Add_Click({
    try { Start-BulkFix } catch { Show-Error 'The bulk fix could not start.' $_ }
})

$btnClose.Add_Click({
    try { $form.Close() } catch { }
})

$cmbFilter.Add_SelectedIndexChanged({
    try { Fill-DeviceList } catch { }
})

$miPage.Add_Click({
    try { Open-DevicePage } catch { Show-Error 'Could not open the vendor page.' $_ }
})

$miFix.Add_Click({
    try { Fix-SelectedDevice } catch { Show-Error 'Could not open the fix panel.' $_ }
})

$miCopy.Add_Click({
    try {
        $it = $null
        if ($lvDevices.SelectedItems.Count -gt 0) { $it = $lvDevices.SelectedItems[0] }
        if ($it) {
            $d = $it.Tag
            $txt = [string]$d.Name
            if ($d.Vendor) { $txt = $txt + ' | vendor ' + [string]$d.Vendor }
            if ($d.InstanceId) { $txt = $txt + ' | ' + [string]$d.InstanceId }
            if ($d.HardwareId) { $txt = $txt + ' | ' + [string]$d.HardwareId }
            [System.Windows.Forms.Clipboard]::SetText($txt)
            Set-Status (T 'status.copied')
        }
    } catch { }
})

$lvDevices.Add_DoubleClick({
    try { Open-DevicePage } catch { }
})

$menuDev.Add_Opening({
    try {
        $tickedNow = 0
        foreach ($it in $lvUpdates.Items) { if ($it.Checked) { $tickedNow = $tickedNow + 1 } }
        if ($tickedNow -gt 0) { $miInstall.Text = (T-Fmt 'menu.installTickedN' @([string]$tickedNow)); $miInstall.Enabled = $true }
        else { $miInstall.Text = (T 'menu.installTicked'); $miInstall.Enabled = $false }
    } catch { }
    try {
        $txt = (T 'menu.page')
        if ($lvDevices.SelectedItems.Count -gt 0) {
            $d = $lvDevices.SelectedItems[0].Tag
            if ($d.Vendor) {
                if ($d.VendorUrl) { $txt = (T-Fmt 'menu.pageVendor' @([string]$d.Vendor)) }
                else { $txt = (T-Fmt 'menu.pageWhere' @([string]$d.Vendor)) }
            }
        }
        $miPage.Text = $txt
    } catch { }
})

$lvUpdates.Add_ItemChecked({
    try { Update-InstallButton } catch { }
})

$form.Add_Shown({
    # the render path drives the window itself, in an order it can photograph
    if ($script:RenderMode) { return }
    try { $form.Activate() } catch { }
    try { On-Shown } catch { Show-Error 'Startup failed.' $_ }
    try { Start-UpdateCheck -CheckOnly } catch { }
})

$form.Add_FormClosing({
    param($sender, $e)
    try { Stop-DeviceRetry } catch { }
    try {
        if ($S['Busy']) {
            $e.Cancel = $true
            [System.Windows.Forms.MessageBox]::Show((T 'dlg.stillWorking'), 'PC Care', 'OK', 'Information') | Out-Null
        }
    } catch { }
})

# =====================================================================
# Render mode: build the real window, draw it, write the pictures, leave.
# This exists because every claim about this window used to rest on a copy of
# it drawn by a different program. Here the form itself is asked to draw, on a
# machine that may have nobody in front of it: a build runner.
# Nothing is installed, nothing is sent, no dialog is opened, no key is read.
# =====================================================================
function Get-BitmapInk {
    # How much of a drawn bitmap is actually drawn. A draw that produced
    # nothing is the failure this is here to catch, so the pixels are checked
    # and not just the size of the file.
    param($Bitmap, [int]$Step = 6)
    $w = 0
    $h = 0
    try { $w = [int]$Bitmap.Width; $h = [int]$Bitmap.Height } catch { return @{ colors = 0; ink = 0 } }
    if ($w -le 0 -or $h -le 0) { return @{ colors = 0; ink = 0 } }
    $seen = @{}
    $total = 0
    $ink = 0
    for ($y = 0; $y -lt $h; $y += $Step) {
        for ($x = 0; $x -lt $w; $x += $Step) {
            $c = $null
            try { $c = $Bitmap.GetPixel($x, $y) } catch { continue }
            $total = $total + 1
            $k = ([string]$c.R + ',' + [string]$c.G + ',' + [string]$c.B)
            if (-not $seen.ContainsKey($k)) { $seen[$k] = 1 }
            # the sheet is cleared to magenta first, so anything still magenta
            # is a part of the window that was never drawn
            if (-not ($c.R -eq 255 -and $c.G -eq 0 -and $c.B -eq 255)) { $ink = $ink + 1 }
        }
    }
    $pct = 0
    if ($total -gt 0) { $pct = [int][math]::Round(100.0 * $ink / $total) }
    return @{ colors = $seen.Count; ink = $pct }
}

function Get-BitmapEdges {
    # The width of the flat band along each edge of a drawn bitmap, and whether
    # that band is the colour of the sheet underneath (nothing was painted
    # there) or something else. This is how a strip that is not painted is
    # told apart from a strip that is painted but happens to be plain.
    param($Bitmap, $Probe, [int]$Max = 40)
    $w = 0; $h = 0
    try { $w = [int]$Bitmap.Width; $h = [int]$Bitmap.Height } catch { return @{ left = 0; right = 0; top = 0; bottom = 0; probe = $false } }
    $out = @{ left = 0; right = 0; top = 0; bottom = 0; probe = $false }
    if ($w -lt 4 -or $h -lt 4) { return $out }
    $midY = [int]($h / 2)
    $midX = [int]($w / 2)
    $c0 = $null
    try { $c0 = $Bitmap.GetPixel(0, $midY) } catch { return $out }
    $out['probe'] = ([bool]($Probe -and $c0.R -eq $Probe.R -and $c0.G -eq $Probe.G -and $c0.B -eq $Probe.B))
    $n = 0
    while ($n -lt $Max -and $n -lt $w) {
        $c = $null
        try { $c = $Bitmap.GetPixel($n, $midY) } catch { break }
        if (-not ($c.R -eq $c0.R -and $c.G -eq $c0.G -and $c.B -eq $c0.B)) { break }
        $n = $n + 1
    }
    $out['left'] = $n
    $n = 0
    while ($n -lt $Max -and $n -lt $w) {
        $c = $null
        try { $c = $Bitmap.GetPixel(($w - 1 - $n), $midY) } catch { break }
        if (-not ($c.R -eq $c0.R -and $c.G -eq $c0.G -and $c.B -eq $c0.B)) { break }
        $n = $n + 1
    }
    $out['right'] = $n
    $cT = $null
    try { $cT = $Bitmap.GetPixel($midX, 0) } catch { $cT = $null }
    $n = 0
    if ($null -ne $cT) {
        while ($n -lt $Max -and $n -lt $h) {
            $c = $null
            try { $c = $Bitmap.GetPixel($midX, $n) } catch { break }
            if (-not ($c.R -eq $cT.R -and $c.G -eq $cT.G -and $c.B -eq $cT.B)) { break }
            $n = $n + 1
        }
    }
    $out['top'] = $n
    $n = 0
    if ($null -ne $cT) {
        while ($n -lt $Max -and $n -lt $h) {
            $c = $null
            try { $c = $Bitmap.GetPixel($midX, ($h - 1 - $n)) } catch { break }
            if (-not ($c.R -eq $cT.R -and $c.G -eq $cT.G -and $c.B -eq $cT.B)) { break }
            $n = $n + 1
        }
    }
    $out['bottom'] = $n
    return $out
}

function Invoke-RenderShots {
    $dir = [string]$script:RenderOut
    if (-not $dir) { $dir = Join-Path ([System.IO.Path]::GetTempPath()) 'pc-care-renders' }
    try { $dir = [System.IO.Path]::GetFullPath($dir) } catch { }
    try { $null = New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop } catch {
        Write-Host ('RENDER FAILED: the output folder could not be made: ' + $dir)
        return 2
    }

    $facts = [ordered]@{}
    $facts['mode'] = 'Render'
    $facts['version'] = [string]$ScriptVersion
    $facts['lang'] = [string]$script:Lang
    $facts['outDir'] = $dir
    $facts['powershell'] = [string]$PSVersionTable.PSVersion.ToString()
    $facts['os'] = [Environment]::OSVersion.VersionString
    $facts['userInteractive'] = [bool][Environment]::UserInteractive
    $facts['sessionId'] = ''
    try { $facts['sessionId'] = [string](Get-Process -Id $PID).SessionId } catch { }
    $facts['screen'] = ''
    try { $facts['screen'] = ([string][System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Width + 'x' + [string][System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Height) } catch { }
    $facts['shown'] = 'no'
    $facts['strategy'] = ''
    $facts['dpi'] = ''
    $facts['error'] = ''
    $facts['shots'] = @()

    $pump = {
        param([int]$Ms)
        $until = (Get-Date).AddMilliseconds($Ms)
        while ((Get-Date) -lt $until) {
            try { [System.Windows.Forms.Application]::DoEvents() } catch { }
            Start-Sleep -Milliseconds 50
        }
    }

    # ---- can this session show a window at all? A runner may not have a
    # desktop in front of it. Showing is the truest test; if it is refused,
    # creating the controls without a window is enough for a draw.
    # The picture must be the client area and nothing else. A form drawn to a
    # bitmap brings its caption and border with it, so a bitmap the size of the
    # client area cut the bottom strip off every picture taken so far. With no
    # border, the window is exactly its client area.
    try { $form.FormBorderStyle = 'None' } catch { }
    try { $form.PerformLayout() } catch { }

    $built = $false
    try {
        $form.Show()
        $facts['shown'] = 'yes'
        $facts['strategy'] = 'show'
        $built = $true
    } catch {
        $facts['error'] = [string]$_.Exception.Message
        Log-Line ('render: the window could not be shown: ' + [string]$_.Exception.Message)
        try {
            $form.CreateControl()
            $null = $form.Handle
            $facts['strategy'] = 'create'
            $built = $true
        } catch {
            $facts['error'] = [string]$facts['error'] + ' | create: ' + [string]$_.Exception.Message
            Log-Line ('render: the controls could not be created either: ' + [string]$_.Exception.Message)
        }
    }

    if (-not $built) {
        $facts['error'] = [string]$facts['error'] + ' | the form could not be built'
        try {
            $json = ($facts | ConvertTo-Json -Depth 6)
            [System.IO.File]::WriteAllText((Join-Path $dir 'render-summary.json'), $json, (New-Object System.Text.UTF8Encoding($false)))
        } catch { }
        Write-Host 'RENDER FAILED: the window could not be built in this session.'
        Write-Host ('  error: ' + [string]$facts['error'])
        return 2
    }

    try { $facts['dpi'] = [string]$form.DeviceDpi } catch { }
    try { $facts['formSize'] = ([string]$form.Width + 'x' + [string]$form.Height) } catch { }
    try { $facts['clientSize'] = ([string]$form.ClientSize.Width + 'x' + [string]$form.ClientSize.Height) } catch { }
    Log-Line ('render: window ' + [string]$facts['formSize'] + ', client ' + [string]$facts['clientSize'] + ', border ' + [string]$form.FormBorderStyle)
    try { $form.PerformLayout() } catch { }
    & $pump 700

    # The devices tab is chosen first and the read happens after it, in the
    # order the window itself uses. Choosing a tab clears the status line on
    # purpose, so a read taken before the tab is chosen would have its sentence
    # wiped and the picture would show an empty strip.
    try { Set-MainTab -Key 'devices' } catch { }
    & $pump 300
    try { On-Shown } catch { Log-Line ('render: the device list could not be read: ' + [string]$_.Exception.Message) }
    & $pump 400

    if ($script:RenderScan) {
        try {
            Start-Search
            $until = (Get-Date).AddSeconds(240)
            while ($S['Busy'] -and (Get-Date) -lt $until) { & $pump 250 }
            Log-Line 'render: the update search finished'
        } catch {
            Log-Line ('render: the update search could not run: ' + [string]$_.Exception.Message)
        }
    }

    if ($script:RenderJournal) {
        $bk = Join-Path ([System.IO.Path]::GetTempPath()) 'pc-care-render-backup'
        try { $null = New-Item -ItemType Directory -Path $bk -Force } catch { }
        try { [System.IO.File]::WriteAllText((Join-Path $bk 'oem99.inf'), 'sample') } catch { }
        Add-InstallJournal -Entries @(@{ time = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'); device = (T 'sample.ok'); instance = 'SAMPLE-OK'; installed = '2.0.0.0'; was = '1.0.0.0'; inf = 'oem99.inf'; backup = $bk; title = 'render sample' })
        Log-Line 'render: a made-up install record was written so the undo button can be photographed'
        try { Update-UndoButton } catch { }
    }

    if ($script:RenderSwitchTo) {
        # the header fault only appeared when the language was actually changed,
        # so the picture has to be of a window that was switched, not a fresh one
        $was = [string]$script:Lang
        try {
            $script:Lang = [string]$script:RenderSwitchTo
            Apply-Language
            $facts['switchedFrom'] = $was
            $facts['switchedTo'] = [string]$script:Lang
            Log-Line ('render: the language was switched from ' + $was + ' to ' + [string]$script:Lang + ' before the pictures')
        } catch {
            $facts['switchError'] = [string]$_.Exception.Message
            Log-Line ('render: the language switch failed: ' + [string]$_.Exception.Message)
        }
        & $pump 600
    }

    $blank = 0
    foreach ($key in @('devices', 'health', 'maint', 'report')) {
        $shot = [ordered]@{ tab = $key; file = ''; width = 0; height = 0; bytes = 0; colors = 0; ink = 0; ok = $false; error = '' }
        # a screen refuses to build while the program thinks it is busy, and a
        # refusal would leave an empty tab. Nothing is running here: clear it.
        try { $S['Busy'] = $false } catch { }
        try {
            # the devices tab is already the chosen one, and choosing it again
            # would clear the status line the read just wrote
            if ($key -ne 'devices') { Set-MainTab -Key $key }
        } catch {
            $shot['error'] = [string]$_.Exception.Message
            Log-Line ('render: the tab ' + $key + ' could not be built: ' + [string]$_.Exception.Message)
        }
        & $pump 900
        if ($key -eq 'health') {
            # the health screen fills itself from a background check. Photograph
            # it only once the report is actually here, and say so if it is not:
            # a blank pane is not a picture of anything.
            $until = (Get-Date).AddSeconds(240)
            while ($null -eq $S['Health'] -and (Get-Date) -lt $until) { & $pump 250 }
            $waited = 0
            try { $waited = [int]((Get-Date) - ($until.AddSeconds(-240))).TotalSeconds } catch { $waited = 0 }
            $shot['waited'] = $waited
            if ($null -eq $S['Health']) {
                $shot['error'] = 'the health report never arrived, so there was nothing to draw'
                Log-Line 'render: the health report never arrived'
            } else {
                # one more turn of the message loop so the cards are laid out
                & $pump 1200
                if ([int]$script:RenderScroll -gt 0) {
                    # every card added from here on lands below the fold, so the
                    # picture has to be able to go down the stack
                    try {
                        $st = $script:HealthStack
                        if ($st) {
                            $st.VerticalScroll.Value = [int]$script:RenderScroll
                            $st.PerformLayout()
                            $shot['scrolledTo'] = [int]$script:RenderScroll
                            Log-Line ('render: the health stack was scrolled to ' + [string]$script:RenderScroll + ' pixels')
                        } else {
                            Log-Line 'render: there was no health stack to scroll'
                        }
                    } catch {
                        Log-Line ('render: the health stack could not be scrolled: ' + [string]$_.Exception.Message)
                    }
                    & $pump 600
                }
            }
        }
        try { $form.Refresh() } catch { }
        & $pump 250

        $w = 0
        $h = 0
        try { $w = [int]$form.ClientSize.Width; $h = [int]$form.ClientSize.Height } catch { }
        if ($w -lt 10 -or $h -lt 10) {
            $shot['error'] = 'the window has no size'
            $facts['shots'] = @($facts['shots']) + $shot
            $blank = $blank + 1
            continue
        }

        $bmp = $null
        $bmp2 = $null
        try {
            $rect = New-Object System.Drawing.Rectangle(0, 0, $w, $h)

            # pass one: a sheet in a colour the window never uses, so a part of
            # it that was never painted cannot pass for a quiet part
            $bmp = New-Object System.Drawing.Bitmap($w, $h)
            $g = [System.Drawing.Graphics]::FromImage($bmp)
            $g.Clear([System.Drawing.Color]::Magenta)
            $g.Dispose()
            $form.DrawToBitmap($bmp, $rect)
            $ink = Get-BitmapInk -Bitmap $bmp
            $edges = Get-BitmapEdges -Bitmap $bmp -Probe ([System.Drawing.Color]::Magenta)
            $shot['colors'] = [int]$ink.colors
            $shot['ink'] = [int]$ink.ink
            $shot['width'] = $w
            $shot['height'] = $h
            $shot['edgeLeft'] = [int]$edges['left']
            $shot['edgeRight'] = [int]$edges['right']
            $shot['edgeTop'] = [int]$edges['top']
            $shot['edgeBottom'] = [int]$edges['bottom']
            $shot['edgeUnpainted'] = [bool]$edges['probe']

            # pass two: the picture a person looks at, painted the way the window
            # looks on a screen, its own background first and the window on top
            $bmp2 = New-Object System.Drawing.Bitmap($w, $h)
            $g2 = [System.Drawing.Graphics]::FromImage($bmp2)
            $g2.Clear($form.BackColor)
            $g2.Dispose()
            $form.DrawToBitmap($bmp2, $rect)
            $shot['bgEdgeLeft'] = [int](Get-BitmapEdges -Bitmap $bmp2 -Probe $form.BackColor)['left']

            $name = 'pc-care-' + [string]$script:Lang + '-' + $key + '.png'
            $path = Join-Path $dir $name
            $bmp2.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
            $shot['file'] = $name
            try { $shot['bytes'] = [int](Get-Item -LiteralPath $path).Length } catch { }
            # drawn means: it has real colours in it, and most of it is not the
            # magenta sheet underneath
            if ([int]$shot['colors'] -ge 8 -and [int]$shot['ink'] -ge 60) { $shot['ok'] = $true }
            else { $blank = $blank + 1 }
        } catch {
            $shot['error'] = [string]$_.Exception.Message
            Log-Line ('render: the tab ' + $key + ' could not be drawn: ' + [string]$_.Exception.Message)
            $blank = $blank + 1
        } finally {
            if ($null -ne $bmp) { try { $bmp.Dispose() } catch { } }
            if ($null -ne $bmp2) { try { $bmp2.Dispose() } catch { } }
        }
        $facts['shots'] = @($facts['shots']) + $shot
        Write-Host ('  ' + [string]$shot['tab'] + ': ' + [string]$shot['file'] + ' ' + [string]$shot['width'] + 'x' + [string]$shot['height'] + ', ' + [string]$shot['colors'] + ' colours, ' + [string]$shot['ink'] + '% drawn, ok=' + [string]$shot['ok'] + ', edges L' + [string]$shot['edgeLeft'] + '/R' + [string]$shot['edgeRight'] + '/T' + [string]$shot['edgeTop'] + '/B' + [string]$shot['edgeBottom'] + $(if ([bool]$shot['edgeUnpainted']) { ' (unpainted)' } else { '' }) + $(if ([string]$shot['error']) { ', ' + [string]$shot['error'] } else { '' }))
    }

    try { $json = ($facts | ConvertTo-Json -Depth 6); [System.IO.File]::WriteAllText((Join-Path $dir 'render-summary.json'), $json, (New-Object System.Text.UTF8Encoding($false))) } catch { }

    Write-Host ('render: ' + [string]$script:Lang + ', shown=' + [string]$facts['shown'] + ', strategy=' + [string]$facts['strategy'] + ', dpi=' + [string]$facts['dpi'] + ', screen=' + [string]$facts['screen'] + ', userInteractive=' + [string]$facts['userInteractive'])
    if ($blank -gt 0) {
        Write-Host ('RENDER INCOMPLETE: ' + [string]$blank + ' of 4 pictures came out blank. The window was built but nothing was drawn into it.')
        return 3
    }
    Write-Host 'RENDER OK: four pictures, all of them drawn.'
    return 0
}

if ($Mode -eq 'Render') {
    $renderCode = 4
    try {
        $renderCode = [int](Invoke-RenderShots)
    } catch {
        $m = ''
        try { $m = [string]$_.Exception.Message } catch { $m = 'unknown' }
        Log-Line ('render: stopped by an error: ' + $m)
        Write-Host ('RENDER FAILED: ' + $m)
        $renderCode = 4
    }
    Log-Line ('render: finished with code ' + [string]$renderCode)
    try { if ($S['Timer']) { $S['Timer'].Stop() } } catch { }
    try { if ($S['UpdateTimer']) { $S['UpdateTimer'].Stop() } } catch { }
    try { $form.Dispose() } catch { }
    exit $renderCode
}

try {
    [System.Windows.Forms.Application]::Run($form)
} catch {
    $m = [string]$_.Exception.Message
    Log-Line ('FATAL: ' + $m)
    try {
        $p = Join-Path $S['OutDir'] 'pc-care-error.txt'
        [System.IO.File]::WriteAllText($p, ('PC Care stopped.' + "`r`n" + $m + "`r`n" + [string]$_.ScriptStackTrace))
    } catch { }
    try { [System.Windows.Forms.MessageBox]::Show(('PC Care stopped.' + "`r`n`r`n" + $m), 'PC Care', 'OK', 'Error') | Out-Null } catch { }
}

Log-Line 'run end: window closed'
try { if ($S['Timer']) { $S['Timer'].Stop() } } catch { }
try { $form.Dispose() } catch { }
exit 0
