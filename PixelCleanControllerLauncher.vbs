Dim shell, fso, scriptDir, controllerPath, command, exitCode

Set shell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")

scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
controllerPath = scriptDir & "\PixelCleanController.ps1"
command = """" & shell.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File """ & controllerPath & """"

shell.CurrentDirectory = scriptDir
exitCode = shell.Run(command, 0, True)
WScript.Quit exitCode
