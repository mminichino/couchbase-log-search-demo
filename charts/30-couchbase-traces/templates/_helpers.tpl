{{- define "couchbase-traces.labels" -}}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/part-of: logdemo
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end -}}

{{- define "couchbase-traces.image" -}}
{{- $reg := .root.Values.imageRegistry -}}
{{- if $reg -}}
{{ printf "%s/%s" $reg .image }}
{{- else -}}
{{ .image }}
{{- end -}}
{{- end -}}

{{- define "couchbase-traces.defaultSources" -}}
{{- $otelBucket := .Values.couchbase.otelBucket | default "otel" -}}
{{- $otelScope := .Values.couchbase.otelScope | default "default" -}}
{{- $connName := .Values.couchbase.connectionName | default "Couchbase" -}}
{{- $sources := list -}}
{{- if .Values.couchbase.appEvents.enabled -}}
{{- $appEvents := dict
  "name" (.Values.couchbase.appEvents.name | default "App Events")
  "kind" "log"
  "connection" $connName
  "from" (dict
    "databaseName" (.Values.couchbase.appEvents.bucket | default "logs")
    "scopeName" (.Values.couchbase.appEvents.scope | default "app")
    "tableName" (.Values.couchbase.appEvents.collection | default "events")
  )
  "timestampValueExpression" "ts"
  "timestampFormat" "iso8601"
  "displayedTimestampValueExpression" "ts"
  "searchIndexName" (.Values.couchbase.appEvents.searchIndex | default "events_fts")
  "implicitColumnExpression" "message"
  "serviceNameExpression" "service"
  "bodyExpression" "message"
  "severityTextExpression" "`level`"
  "traceIdExpression" "trace_id"
  "spanIdExpression" "span_id"
  "defaultTableSelectExpression" "ts,service,`level`,message,region,http_status,duration_ms"
-}}
{{- $sources = append $sources $appEvents -}}
{{- end -}}
{{- $otelLogs := dict
  "name" "Logs"
  "kind" "log"
  "connection" $connName
  "from" (dict "databaseName" $otelBucket "scopeName" $otelScope "tableName" "otel_logs")
  "timestampValueExpression" "Timestamp"
  "timestampFormat" "iso8601"
  "displayedTimestampValueExpression" "Timestamp"
  "searchIndexName" "fts_otel_logs"
  "implicitColumnExpression" "Body"
  "serviceNameExpression" "ServiceName"
  "bodyExpression" "Body"
  "eventAttributesExpression" "LogAttributes"
  "resourceAttributesExpression" "ResourceAttributes"
  "defaultTableSelectExpression" "Timestamp,ServiceName,SeverityText,Body"
  "severityTextExpression" "SeverityText"
  "severityNumberExpression" "SeverityNumber"
  "eventNameExpression" "EventName"
  "traceIdExpression" "TraceId"
  "spanIdExpression" "SpanId"
  "traceSourceId" "Traces"
  "metricSourceId" "Metrics"
-}}
{{- $otelTraces := dict
  "name" "Traces"
  "kind" "trace"
  "connection" $connName
  "from" (dict "databaseName" $otelBucket "scopeName" $otelScope "tableName" "otel_traces")
  "timestampValueExpression" "Timestamp"
  "timestampFormat" "iso8601"
  "displayedTimestampValueExpression" "Timestamp"
  "searchIndexName" "fts_otel_traces"
  "implicitColumnExpression" "SpanName"
  "serviceNameExpression" "ServiceName"
  "eventAttributesExpression" "SpanAttributes"
  "resourceAttributesExpression" "ResourceAttributes"
  "defaultTableSelectExpression" "Timestamp,ServiceName,StatusCode,round(Duration/1e6),SpanName"
  "traceIdExpression" "TraceId"
  "spanIdExpression" "SpanId"
  "durationExpression" "Duration"
  "durationPrecision" 9
  "parentSpanIdExpression" "ParentSpanId"
  "spanNameExpression" "SpanName"
  "spanKindExpression" "SpanKind"
  "statusCodeExpression" "StatusCode"
  "statusMessageExpression" "StatusMessage"
  "spanEventsValueExpression" "Events"
  "spanLinksValueExpression" "Links"
  "logSourceId" "Logs"
  "sessionSourceId" "Sessions"
  "metricSourceId" "Metrics"
-}}
{{- $otelMetrics := dict
  "name" "Metrics"
  "kind" "metric"
  "connection" $connName
  "from" (dict "databaseName" $otelBucket "scopeName" $otelScope "tableName" "")
  "timestampValueExpression" "TimeUnix"
  "timestampFormat" "iso8601"
  "resourceAttributesExpression" "ResourceAttributes"
  "metricTables" (dict
    "gauge" "otel_metrics_gauge"
    "histogram" "otel_metrics_histogram"
    "sum" "otel_metrics_sum"
    "summary" "otel_metrics_summary"
    "exponential histogram" "otel_metrics_exponential_histogram"
  )
  "logSourceId" "Logs"
-}}
{{- $otelSessions := dict
  "name" "Sessions"
  "kind" "session"
  "connection" $connName
  "from" (dict "databaseName" $otelBucket "scopeName" $otelScope "tableName" "otel_sessions")
  "timestampValueExpression" "TimestampTime"
  "timestampFormat" "iso8601"
  "resourceAttributesExpression" "ResourceAttributes"
  "traceSourceId" "Traces"
-}}
{{- $sources = concat $sources (list $otelLogs $otelTraces $otelMetrics $otelSessions) -}}
{{- $sources | toJson -}}
{{- end -}}
