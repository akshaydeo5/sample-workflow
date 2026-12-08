@echo off
rem Collects the details of the current GitHub Actions run and POSTs them as JSON to the consumer service.
rem Call it from the last job of the workflow (needs: every other job, if: always()).
rem
rem Step environment:
rem   GITHUB_TOKEN           token with "actions: read"; used to read this run and its jobs from the GitHub API
rem   CONSUMER_SERVICE_URL   full URL the payload is POSTed to; when empty the payload is only printed
rem All GITHUB_* and RUNNER_* variables are set by GitHub Actions.
rem The script never fails the workflow: problems are shown as warnings.

setlocal EnableDelayedExpansion

if defined RUNNER_TEMP (set "WORK=!RUNNER_TEMP!\workflow-report") else (set "WORK=!TEMP!\workflow-report")
if not exist "!WORK!" mkdir "!WORK!"
set "JOBS=!WORK!\jobs.json"
set "PAYLOAD=!WORK!\payload.json"
if not defined GITHUB_API_URL set "GITHUB_API_URL=https://api.github.com"
if not defined GITHUB_SERVER_URL set "GITHUB_SERVER_URL=https://github.com"
set "RUN_URL=!GITHUB_SERVER_URL!/!GITHUB_REPOSITORY!/actions/runs/!GITHUB_RUN_ID!"

rem 1. The run and its jobs from the GitHub API (null when they cannot be read).
set "RUN_FILE=!WORK!\run.json"
set "RUN_API=!GITHUB_API_URL!/repos/!GITHUB_REPOSITORY!/actions/runs/!GITHUB_RUN_ID!"
if not defined GITHUB_TOKEN echo ::warning::GITHUB_TOKEN is not set; the payload has no jobs and no times
call :get "!RUN_API!" "!RUN_FILE!"
call :get "!RUN_API!/attempts/!GITHUB_RUN_ATTEMPT!/jobs?per_page=100" "!JOBS!"

rem 2. Start time, end time, duration and overall status. This job is still running, so only the
rem    finished jobs count (skipped ones are left out):
rem    start  = run_started_at of the run (else the first job start)
rem    end    = the last completed_at among the finished jobs (else now)
rem    status = failure if a job failed or timed out, else cancelled if a job was cancelled, else success
rem    cmd cannot read JSON, so PowerShell (part of Windows) does this.
set "PS=$ErrorActionPreference='Stop'; function T($v) { if ($v) { ([datetime]$v).ToUniversalTime() } };"
set "PS=!PS! $run = Get-Content -Raw $env:RUN_FILE | ConvertFrom-Json;"
set "PS=!PS! $jobs = @((Get-Content -Raw $env:JOBS | ConvertFrom-Json).jobs | Where-Object { $_.status -eq 'completed' -and $_.conclusion -ne 'skipped' });"
set "PS=!PS! $c = @($jobs | ForEach-Object { $_.conclusion });"
set "PS=!PS! if ($c | Where-Object { $_ -in 'failure','timed_out','startup_failure' }) { $status = 'failure' } elseif ($c -contains 'cancelled') { $status = 'cancelled' } elseif ($c.Count) { $status = 'success' } else { $status = 'unknown' };"
set "PS=!PS! $start = T $run.run_started_at; if (-not $start) { $start = $jobs | ForEach-Object { T $_.started_at } | Sort-Object | Select-Object -First 1 };"
set "PS=!PS! $end = $jobs | ForEach-Object { T $_.completed_at } | Sort-Object | Select-Object -Last 1; if (-not $end) { $end = [datetime]::UtcNow };"
set "PS=!PS! 'WF_STATUS=' + $status; 'WF_END=' + $end.ToString('s') + 'Z';"
set "PS=!PS! if ($start) { 'WF_START=' + $start.ToString('s') + 'Z'; 'WF_DURATION=' + [int]($end - $start).TotalSeconds }"
set "WF_STATUS=unknown"
set "WF_START="
set "WF_END="
set "WF_DURATION="
powershell -NoProfile -ExecutionPolicy Bypass -Command "!PS!" > "!WORK!\times.txt"
if errorlevel 1 echo ::warning::could not work out the start time, end time and status
for /f "usebackq tokens=1* delims==" %%a in ("!WORK!\times.txt") do set "%%a=%%b"
echo Status !WF_STATUS!, start !WF_START!, end !WF_END!, duration !WF_DURATION! s

rem 3. Payload: run details from the environment, the times and status, then the jobs.
> "!PAYLOAD!" echo {
call :put status              WF_STATUS
call :put startTime           WF_START
call :put endTime             WF_END
call :put durationSeconds     WF_DURATION
call :put repository          GITHUB_REPOSITORY
call :put refName             GITHUB_REF_NAME
call :put ref                 GITHUB_REF
call :put refType             GITHUB_REF_TYPE
call :put sha                 GITHUB_SHA
call :put runId               GITHUB_RUN_ID
call :put runNumber           GITHUB_RUN_NUMBER
call :put runAttempt          GITHUB_RUN_ATTEMPT
call :put runUrl              RUN_URL
call :put workflow            GITHUB_WORKFLOW
call :put job                 GITHUB_JOB
call :put eventName           GITHUB_EVENT_NAME
call :put actor               GITHUB_ACTOR
call :put triggeringActor     GITHUB_TRIGGERING_ACTOR
call :put serverUrl           GITHUB_SERVER_URL
call :put apiUrl              GITHUB_API_URL
call :put workspace           GITHUB_WORKSPACE
call :put runnerName          RUNNER_NAME
call :put runnerOs            RUNNER_OS
call :put runnerArch          RUNNER_ARCH
call :put runnerTemp          RUNNER_TEMP
call :put ci                  CI
call :put githubActions       GITHUB_ACTIONS
>> "!PAYLOAD!" echo   "jobs":
type "!JOBS!" >> "!PAYLOAD!"
>> "!PAYLOAD!" echo }
echo Payload written to !PAYLOAD!

rem 4. Send it.
if not defined CONSUMER_SERVICE_URL (
    echo CONSUMER_SERVICE_URL is not set; payload not sent:
    type "!PAYLOAD!"
    exit /b 0
)
set "CODE=000"
if exist "!WORK!\response.txt" del "!WORK!\response.txt"
curl -sS --retry 3 -X POST -H "Content-Type: application/json" --data-binary "@!PAYLOAD!" -o "!WORK!\response.txt" -w "%%{http_code}" "!CONSUMER_SERVICE_URL!" > "!WORK!\code.txt"
set /p CODE=<"!WORK!\code.txt"
echo POST !CONSUMER_SERVICE_URL! returned HTTP !CODE!
if exist "!WORK!\response.txt" type "!WORK!\response.txt" & echo.
if not "!CODE:~0,1!"=="2" echo ::warning::the consumer service did not accept the payload ^(HTTP !CODE!^)
exit /b 0

:put
rem Appends  "key": "value",  where value is the environment variable named by %2, escaped for JSON.
set "v=!%~2!"
if defined v set "v=!v:\=\\!"
if defined v set "v=!v:"=\"!"
>> "!PAYLOAD!" echo   "%~1": "!v!",
exit /b 0

:get
rem Saves the GitHub API response of URL %1 in file %2; the file holds null when it cannot be read.
> "%~2" echo null
if not defined GITHUB_TOKEN exit /b 0
curl -sS -f --retry 3 -H "Authorization: Bearer !GITHUB_TOKEN!" -H "Accept: application/vnd.github+json" -o "%~2.tmp" "%~1"
if errorlevel 1 (echo ::warning::could not read %~1) else (move /y "%~2.tmp" "%~2" >nul)
exit /b 0
