#!/usr/bin/env node

const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '..');
const buildGradlePath = path.join(root, 'android', 'app', 'build.gradle.kts');
const keyPropertiesPath = path.join(root, 'android', 'key.properties');
const pubspecPath = path.join(root, 'pubspec.yaml');

let failed = false;

function pass(message) {
  console.log(`PASS ${message}`);
}

function fail(message) {
  failed = true;
  console.error(`FAIL ${message}`);
}

function readText(filePath) {
  return fs.readFileSync(filePath, 'utf8');
}

function parseProperties(raw) {
  const result = new Map();
  for (const line of raw.split(/\r?\n/)) {
    const trimmed = line.trim();
    if (!trimmed || trimmed.startsWith('#')) continue;
    const index = trimmed.indexOf('=');
    if (index === -1) continue;
    const key = trimmed.slice(0, index).trim();
    const value = trimmed.slice(index + 1).trim();
    result.set(key, value);
  }
  return result;
}

if (!fs.existsSync(buildGradlePath)) {
  fail('android/app/build.gradle.kts was not found');
} else {
  const buildGradle = readText(buildGradlePath);

  if (/signingConfig\s*=\s*signingConfigs\.getByName\("debug"\)/.test(buildGradle)) {
    fail('release build still signs with debug signing config');
  } else {
    pass('release build does not use debug signing config');
  }

  const applicationIdMatch = buildGradle.match(/applicationId\s*=\s*"([^"]+)"/);
  const applicationId = applicationIdMatch ? applicationIdMatch[1] : '';
  if (!applicationId) {
    fail('applicationId was not found');
  } else if (applicationId.startsWith('com.example.')) {
    fail(`applicationId must not be a com.example.* id (${applicationId})`);
  } else {
    pass(`applicationId is production-like (${applicationId})`);
  }
}

if (!fs.existsSync(keyPropertiesPath)) {
  fail('Missing android/key.properties for release signing');
} else {
  const properties = parseProperties(readText(keyPropertiesPath));
  const required = ['storeFile', 'storePassword', 'keyAlias', 'keyPassword'];
  const missing = required.filter((key) => !properties.get(key));
  if (missing.length > 0) {
    fail(`android/key.properties is missing required keys: ${missing.join(', ')}`);
  } else {
    pass('android/key.properties contains required signing keys');
  }
}

if (!fs.existsSync(pubspecPath)) {
  fail('pubspec.yaml was not found');
} else {
  const pubspec = readText(pubspecPath);
  const versionMatch = pubspec.match(/^version:\s*([^\s]+)\s*$/m);
  if (!versionMatch) {
    fail('pubspec.yaml version was not found');
  } else if (!/^[^+]+\+\d+$/.test(versionMatch[1])) {
    fail(`pubspec.yaml version must include +buildNumber (${versionMatch[1]})`);
  } else {
    pass(`pubspec.yaml version includes build number (${versionMatch[1]})`);
  }
}

if (failed) {
  console.error('Release signing preflight failed.');
  process.exit(1);
}

console.log('Release signing preflight passed.');
