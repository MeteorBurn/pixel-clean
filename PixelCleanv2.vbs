Dim WSHShell, objExec, activePlanGUID, regKey, originalMonitorTimeoutHex, originalMonitorTimeoutSeconds, originalMonitorTimeoutDec
Dim monindex, currentValue, proposedValue, output, lines, line, i, commandExitCode, getVcpOutput
Dim originalTimeoutDetermined
Dim fso, scriptDir, winddcutilPath, logPath, candidateIndex, capabilitiesOutput

On Error Resume Next ' Enable error handling

Set WSHShell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
winddcutilPath = scriptDir & "\winddcutil.exe"
logPath = scriptDir & "\PixelCleanv2.log"

' Initialize flag
originalTimeoutDetermined = False

Sub LogMessage(message)
    Dim logFile
    On Error Resume Next
    Set logFile = fso.OpenTextFile(logPath, 8, True)
    logFile.WriteLine Now & " - " & message
    logFile.Close
End Sub

' Define a cleanup function to restore the original monitor timeout
Sub RestoreOriginalMonitorTimeout()
    On Error Resume Next ' Continue if an error occurs during cleanup
    If originalTimeoutDetermined Then
        Err.Clear
        commandExitCode = WSHShell.Run("powercfg /setacvalueindex SCHEME_CURRENT SUB_VIDEO VIDEOIDLE " & originalMonitorTimeoutSeconds, 0, True)
        If Err.Number <> 0 Then
            LogMessage "Error restoring original Windows display timeout: " & Err.Description
        Else
            LogMessage "Original Windows display timeout restored to " & originalMonitorTimeoutSeconds & " seconds. Exit code: " & commandExitCode
        End If
    Else
        LogMessage "Original monitor timeout could not be determined. Please restore it manually."
    End If
End Sub

' Step 1: Get the GUID of the currently active power plan
Set objExec = WSHShell.Exec("reg query ""HKLM\SYSTEM\CurrentControlSet\Control\Power\User\PowerSchemes"" /v ActivePowerScheme")
Do While objExec.Status = 0
    WScript.Sleep 100
Loop
output = objExec.StdOut.ReadAll()

If InStr(output, "ActivePowerScheme") > 0 Then
    activePlanGUID = Trim(Split(output, " ")(UBound(Split(output, " "))))
Else
    LogMessage "Error: Could not find ActivePowerScheme."
    WScript.Quit 1
End If

' Step 2: Construct the registry key for the monitor's timeout value
regKey = "HKLM\SYSTEM\CurrentControlSet\Control\Power\User\PowerSchemes\" & activePlanGUID & _
"\7516b95f-f776-4464-8c53-06167f40cc99\3c0bc021-c8a8-4e07-a973-6b14cbcb2b7e"

' Combine the lines properly without line breaks
regKey = Replace(regKey, vbCrLf, "")

' Step 3: Query the registry to retrieve the monitor's timeout value for AC power
Set objExec = WSHShell.Exec("reg query """ & regKey & """ /v ACSettingIndex")
Do While objExec.Status = 0
    WScript.Sleep 100
Loop
output = objExec.StdOut.ReadAll()

If InStr(output, "ACSettingIndex") > 0 Then
    lines = Split(output, vbCrLf)
    For i = 0 To UBound(lines)
        line = Trim(lines(i))
        If InStr(line, "ACSettingIndex") > 0 Then
            originalMonitorTimeoutHex = Trim(Split(line, " ")(UBound(Split(line, " "))))
            
            ' Convert the hexadecimal value to decimal
            On Error Resume Next ' Prevent script from breaking if conversion fails
            originalMonitorTimeoutSeconds = CLng("&H" & Replace(originalMonitorTimeoutHex, "0x", ""))
            originalMonitorTimeoutDec = originalMonitorTimeoutSeconds / 60
            If Err.Number <> 0 Then
                LogMessage "Error converting ACSettingIndex to decimal: " & Err.Description
                WScript.Quit 1
            End If
            On Error Resume Next
            originalTimeoutDetermined = True
            Exit For
        End If
    Next
Else
    LogMessage "Error: Could not find ACSettingIndex in the registry."
    WScript.Quit 1
End If

' Step 4: Run winddcutil to detect monitors and find the display index
Set objExec = WSHShell.Exec("""" & winddcutilPath & """ detect")
Do While objExec.Status = 0
    WScript.Sleep 100
Loop
output = objExec.StdOut.ReadAll()
lines = Split(output, vbCrLf)

For i = 0 To UBound(lines)
    line = Trim(lines(i))
    If line <> "" Then
        candidateIndex = Trim(Split(line, " ")(0))

        Set objExec = WSHShell.Exec("""" & winddcutilPath & """ capabilities " & candidateIndex)
        Do While objExec.Status = 0
            WScript.Sleep 100
        Loop
        capabilitiesOutput = objExec.StdOut.ReadAll()

        If InStr(capabilitiesOutput, "model(PG32UCDM)") > 0 Then
            monindex = candidateIndex
            Exit For
        End If

        Set objExec = WSHShell.Exec("""" & winddcutilPath & """ getvcp " & candidateIndex & " 0xfd")
        Do While objExec.Status = 0
            WScript.Sleep 100
        Loop
        getVcpOutput = objExec.StdOut.ReadAll()

        If InStr(getVcpOutput, "VCP 0xfd ") > 0 Then
            monindex = candidateIndex
            Exit For
        End If
    End If
Next

If monindex = "" Then
    LogMessage "Monitor PG32UCDM not found. winddcutil detect output: " & Replace(Replace(output, vbCr, " "), vbLf, " ")
    WScript.Quit 1
End If

' Step 5: Run winddcutil to get the current value of register 0xFD
Set objExec = WSHShell.Exec("""" & winddcutilPath & """ getvcp " & monindex & " 0xfd")
Do While objExec.Status = 0
    WScript.Sleep 100
Loop
output = objExec.StdOut.ReadAll()

If InStr(output, "VCP 0xfd ") = 0 Then
    LogMessage "Error reading VCP 0xFD for monitor " & monindex & ". Output: " & Replace(Replace(output, vbCr, " "), vbLf, " ")
    WScript.Quit 1
End If

currentValue = Trim(Split(output, " ")(2))

' Step 6: Calculate proposed values
proposedValue = CInt(currentValue) + 16
LogMessage "start originalTimeout=" & originalMonitorTimeoutSeconds & "s monitor=" & monindex & " vcpFd=" & currentValue & " proposed=" & proposedValue

' Step 7: Change monitor's timeout to 10 minutes to ensure pixel cleaning can complete
commandExitCode = WSHShell.Run("powercfg -change -monitor-timeout-ac 10", 0, True)
If commandExitCode <> 0 Then
    LogMessage "Error setting temporary Windows display timeout. Exit code: " & commandExitCode
    WScript.Quit 1
End If

' Step 8: Run winddcutil to set the pixel cleaning value to the calculated new value
commandExitCode = WSHShell.Run("""" & winddcutilPath & """ setvcp " & monindex & " 0xfd " & proposedValue, 0, True)
LogMessage "cleanCommand exitCode=" & commandExitCode & " waiting=360s"
If commandExitCode <> 0 Then
    RestoreOriginalMonitorTimeout
    WScript.Quit commandExitCode
End If
WScript.Sleep 1000
			 
' Step 9: Wait for 6 minutes
WScript.Sleep 360000

' Step 10: Restore the original monitor timeout and exit
RestoreOriginalMonitorTimeout
WScript.Quit
