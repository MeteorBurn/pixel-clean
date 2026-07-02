Dim shell, fso, scriptDir, controllerPath, command

Set shell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")

scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
controllerPath = scriptDir & "\PixelCleanController.ps1"
command = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File """ & controllerPath & """"

shell.CurrentDirectory = scriptDir
shell.Run command, 0, False
