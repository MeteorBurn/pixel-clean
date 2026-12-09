' Hidden launcher for PixelClean.ps1. No argument: scheduled check (Task Scheduler).
' Argument "clean": start a real pixel-cleaning cycle immediately.
Dim shell, dir, mode, exitCode
Set shell = CreateObject("WScript.Shell")
dir = CreateObject("Scripting.FileSystemObject").GetParentFolderName(WScript.ScriptFullName)

mode = ""
If WScript.Arguments.Count > 0 Then
    If LCase(WScript.Arguments(0)) = "clean" Then mode = " -Clean"
End If

shell.CurrentDirectory = dir
exitCode = shell.Run("""" & shell.ExpandEnvironmentStrings("%SystemRoot%") & _
    "\System32\WindowsPowerShell\v1.0\powershell.exe"" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File """ & _
    dir & "\PixelClean.ps1""" & mode, 0, True)
WScript.Quit exitCode
