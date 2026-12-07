"""Minimal Flask application used to demonstrate the CI/CD pipeline."""
import os
import socket
from datetime import datetime, timezone

from flask import Flask, jsonify

app = Flask(__name__)

APP_VERSION = os.getenv("APP_VERSION", "dev")
APP_ENV = os.getenv("APP_ENV", "local")


@app.route("/")
def index():
    return jsonify(
        message="Hello from the ECS CI/CD pipeline",
        version=APP_VERSION,          # set to the Git commit SHA by the pipeline
        environment=APP_ENV,
        container=socket.gethostname(),  # changes per ECS task, useful to see load balancing
        time=datetime.now(timezone.utc).isoformat(),
    )


@app.route("/health")
def health():
    """Used by the ALB target group and the container health check."""
    return jsonify(status="healthy"), 200


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=int(os.getenv("PORT", "5000")))
