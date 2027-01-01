{{/* Chart name, truncated to the 63-char DNS label limit. */}}
{{- define "zeroday.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "zeroday.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{/* Usage: include "zeroday.selectorLabels" (dict "ctx" . "component" "api") */}}
{{- define "zeroday.selectorLabels" -}}
app.kubernetes.io/name: {{ include "zeroday.name" .ctx }}
app.kubernetes.io/instance: {{ .ctx.Release.Name }}
app.kubernetes.io/component: {{ .component }}
{{- end }}

{{/* Usage: include "zeroday.labels" (dict "ctx" . "component" "api") */}}
{{- define "zeroday.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .ctx.Chart.Name .ctx.Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{ include "zeroday.selectorLabels" . }}
app.kubernetes.io/version: {{ .ctx.Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .ctx.Release.Service }}
{{- end }}

{{- define "zeroday.image" -}}
{{- printf "%s:%s" .Values.image.repository (default .Chart.AppVersion .Values.image.tag) }}
{{- end }}

{{- define "zeroday.configName" -}}
{{- printf "%s-config" (include "zeroday.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "zeroday.secretName" -}}
{{- if .Values.existingSecret }}
{{- .Values.existingSecret }}
{{- else }}
{{- printf "%s-secret" (include "zeroday.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}

{{/* Storage volume source. Local storage needs a shared claim: the API, worker, and migration
     pods all read and write it. With s3 no data lives here, so emptyDir is scratch only. */}}
{{- define "zeroday.storageVolume" -}}
{{- if eq (default "local" (index .Values.config "ZERODAY_STORAGE_BACKEND")) "local" }}
persistentVolumeClaim:
  claimName: {{ required "ZERODAY_STORAGE_BACKEND is local: set persistence.existingClaim to a ReadWriteMany PVC, or use s3" .Values.persistence.existingClaim }}
{{- else }}
emptyDir: {}
{{- end }}
{{- end }}

{{- define "zeroday.storagePath" -}}
{{- default "/var/lib/zeroday/objects" (index .Values.config "ZERODAY_STORAGE_PATH") }}
{{- end }}

{{/* Env shared by every pod that runs the binary: the database URL and optional secrets, all from the Secret. */}}
{{- define "zeroday.secretEnv" -}}
- name: ZERODAY_DATABASE_URL
  valueFrom:
    secretKeyRef:
      name: {{ include "zeroday.secretName" . }}
      key: ZERODAY_DATABASE_URL
- name: ZERODAY_NVD_API_KEY
  valueFrom:
    secretKeyRef:
      name: {{ include "zeroday.secretName" . }}
      key: ZERODAY_NVD_API_KEY
      optional: true
- name: ZERODAY_APP_KEY
  valueFrom:
    secretKeyRef:
      name: {{ include "zeroday.secretName" . }}
      key: ZERODAY_APP_KEY
      optional: true
- name: ZERODAY_METRICS_TOKEN
  valueFrom:
    secretKeyRef:
      name: {{ include "zeroday.secretName" . }}
      key: ZERODAY_METRICS_TOKEN
      optional: true
- name: AWS_ACCESS_KEY_ID
  valueFrom:
    secretKeyRef:
      name: {{ include "zeroday.secretName" . }}
      key: AWS_ACCESS_KEY_ID
      optional: true
- name: AWS_SECRET_ACCESS_KEY
  valueFrom:
    secretKeyRef:
      name: {{ include "zeroday.secretName" . }}
      key: AWS_SECRET_ACCESS_KEY
      optional: true
{{- end }}

{{/* Pod-level fields shared by all three workloads. */}}
{{- define "zeroday.podCommon" -}}
automountServiceAccountToken: false
{{- with .Values.serviceAccountName }}
serviceAccountName: {{ . }}
{{- end }}
{{- with .Values.imagePullSecrets }}
imagePullSecrets:
  {{- toYaml . | nindent 2 }}
{{- end }}
securityContext:
  {{- toYaml .Values.podSecurityContext | nindent 2 }}
{{- end }}
