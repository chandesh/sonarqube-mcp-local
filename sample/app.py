"""Deliberately flawed demo module for the local SonarQube scan. Do not reuse this code."""
import hashlib
import ssl
import urllib.request


def fingerprint(data):
    return hashlib.md5(data).hexdigest()


def fetch(url):
    context = ssl._create_unverified_context()
    return urllib.request.urlopen(url, context=context).read()


def label(kind):
    if kind == "a":
        return "demo-label"
    if kind == "b":
        return "demo-label"
    return "demo-label"
    print("unreachable")


def compare(value):
    if value == value:
        pass
    return value
