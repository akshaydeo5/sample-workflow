"""Build event adapter.

Takes the build event JSON created by the workflow and sends it to consumer-service:
    POST <CONSUMER_API_URL>/api/v1/events/build

Usage:
    python adapter.py --json '{"buildId": "...", "status": "success", ...}'

The base URL of consumer-service is read from the CONSUMER_API_URL environment variable,
for example http://localhost:8004.

Exit code is 0 when consumer-service saved the event, 1 otherwise.
Uses only the Python standard library.
"""
import argparse
import json
import os
import sys
import urllib.error
import urllib.request

BUILD_EVENT_PATH = "/api/v1/events/build"
TIMEOUT_SECONDS = 30

# GitHub job status -> status accepted by consumer-service.
STATUS_MAP = {"success": "Pass", "failure": "Fail", "cancelled": "Canceled"}
DEFAULT_FAILURE_REASON = "The pipeline failed."


def read_arguments():
    """Read the command line; the only input is the build event JSON text."""
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--json", required=True, help="build event JSON text")
    return parser.parse_args()


def parse_event(json_text):
    """Turn the JSON text into a dict; stop with an error when it is not a JSON object."""
    try:
        event = json.loads(json_text)
    except ValueError as error:
        sys.exit(f"The build event is not valid JSON: {error}")
    if not isinstance(event, dict):
        sys.exit("The build event must be a JSON object")
    return event


def convert_status(event):
    """Convert the GitHub job status to the consumer-service status.

    consumer-service accepts Pass / Fail / Canceled, and needs a failureReason for a failed build.
    """
    event["status"] = STATUS_MAP.get(event.get("status"), event.get("status"))
    if event["status"] == "Fail" and not event.get("failureReason"):
        event["failureReason"] = DEFAULT_FAILURE_REASON
    return event


def get_api_url():
    """Build the full endpoint URL from the CONSUMER_API_URL environment variable."""
    base_url = os.environ.get("CONSUMER_API_URL")
    if not base_url:
        sys.exit("CONSUMER_API_URL is not set")
    return base_url.rstrip("/") + BUILD_EVENT_PATH


def send_event(url, event):
    """POST the event and return (HTTP status code, reply as dict).

    The status code is None when consumer-service could not be reached.
    """
    request = urllib.request.Request(
        url,
        data=json.dumps(event).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(request, timeout=TIMEOUT_SECONDS) as response:
            return response.status, read_reply(response.read())
    except urllib.error.HTTPError as error:
        # 4xx / 5xx replies still carry a JSON body with the reason.
        return error.code, read_reply(error.read())
    except (urllib.error.URLError, OSError) as error:
        return None, {"detail": str(getattr(error, "reason", error))}


def read_reply(body):
    """Parse the reply body as JSON; fall back to the raw text when it is not JSON."""
    try:
        return json.loads(body)
    except ValueError:
        return {"detail": body.decode("utf-8", errors="replace")}


def report_result(status_code, reply):
    """Print the outcome and exit with 1 when the event was not saved."""
    if status_code == 200:
        print(f"Saved: eventId={reply.get('eventId')} buildId={reply.get('buildId')} status={reply.get('status')}")
        return
    print(f"Not saved (HTTP {status_code or 'no reply'}): {reply.get('detail')}", file=sys.stderr)
    sys.exit(1)


def main():
    args = read_arguments()
    event = convert_status(parse_event(args.json))
    url = get_api_url()

    print(f"Sending build {event.get('buildId')} ({event['status']}) to {url}")
    status_code, reply = send_event(url, event)
    report_result(status_code, reply)


if __name__ == "__main__":
    main()
