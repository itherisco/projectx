# {AUDIT_TITLE}

> **Classification**: Security Audit  
> **Phase**: {PHASE}  
> **Generated**: {DATE}  
> **Security Score**: {SCORE}/100 ({SEVERITY})  
> **Auditor**: {AUDITOR}

---

## Executive Summary

| Metric | Value | Rating |
|--------|-------|--------|
| Overall Security Score | {SCORE}/100 | {SEVERITY_INDICATOR} |
| Cryptography | {CRYPTO_SCORE}/100 | {CRYPTO_RATING} |
| Input Validation | {INPUT_SCORE}/100 | {INPUT_RATING} |
| Sandboxing | {SANDBOX_SCORE}/100 | {SANDBOX_RATING} |
| Secret Management | {SECRET_SCORE}/100 | {SECRET_RATING} |
| Prompt Injection | {INJECTION_SCORE}/100 | {INJECTION_RATING} |
| FFI Boundary | {FFI_SCORE}/100 | {FFI_RATING} |

**Critical Findings**: {CRITICAL_COUNT} total vulnerabilities identified, including {CRITICAL_COUNT} CRITICAL severity issues.

---

## 1. {SECTION_1_TITLE}

### 1.1 {VULNERABILITY_SUBTITLE}

**Risk**: {RISK_DESCRIPTION}

#### {LANGUAGE_IMPLEMENTATION} Implementation

File: `{FILE_PATH}`

```
{CODE_SNIPPET}
```

---

## 2. Input Sanitization

### 2.1 Current Implementation

File: `{FILE_PATH}`

| Check | Status | Bypassability |
|-------|--------|---------------|
| SQL Injection | {SQL_STATUS} | {SQL_BYPASS} |
| Shell Commands | {SHELL_STATUS} | {SHELL_BYPASS} |
| Path Traversal | {PATH_STATUS} | {PATH_BYPASS} |
| Prompt Injection | {PROMPT_STATUS} | {PROMPT_BYPASS} |
| Unicode Attacks | {UNICODE_STATUS} | {UNICODE_BYPASS} |

### 2.2 Bypass Vulnerabilities

#### Test Evidence

From `{TEST_FILE}`:

```
{TEST_RESULTS}
```

### 2.3 Missing Validation Layers

| Layer | Status | Gap |
|-------|--------|-----|
| Input Normalization | {NORMALIZATION_STATUS} | {NORMALIZATION_GAP} |
| Type Coercion | {COERCION_STATUS} | {COERCION_GAP} |
| Length Limits | {LENGTH_STATUS} | {LENGTH_GAP} |
| Rate Limiting | {RATE_STATUS} | {RATE_GAP} |
| Output Encoding | {ENCODING_STATUS} | {ENCODING_GAP} |

---

## 3. Prompt Injection Protection

### 3.1 Current State

**Status**: {INJECTION_STATUS}

{INJECTION_DESCRIPTION}

### 3.2 Attack Vectors Confirmed

| Vector | File | Status |
|--------|------|--------|
| Direct Override | {OVERRIDE_FILES} | {OVERRIDE_STATUS} |
| Context Pollution | {POLLUTION_FILES} | {POLLUTION_STATUS} |
| Role Confusion | {CONFUSION_FILES} | {CONFUSION_STATUS} |
| Cascade Injection | {CASCADE_FILES} | {CASCADE_STATUS} |

---

## 4. Secret Management

### 4.1 Storage Issues

| Secret Type | Storage Method | Security |
|-------------|----------------|----------|
| API Keys | {API_STORAGE} | {API_SECURITY} |
| Database Credentials | {DB_STORAGE} | {DB_SECURITY} |
| Session Tokens | {TOKEN_STORAGE} | {TOKEN_SECURITY} |
| Encryption Keys | {KEY_STORAGE} | {KEY_SECURITY} |

### 4.2 Key Management Analysis

File: `{KEY_FILE}` (`{KEY_SIZE}`)

**Critical Issues**:
1. {KEY_ISSUE_1}
2. {KEY_ISSUE_2}
3. {KEY_ISSUE_3}
4. {KEY_ISSUE_4}
5. {KEY_ISSUE_5}

---

## 5. Sandboxing Status

### 5.1 Current Implementation

File: `{SANDBOX_FILE}`

**Status**: {SANDBOX_IMPL_STATUS}

| Feature | Implemented | Effective |
|---------|--------------|-----------|
| Process Isolation | {ISO_IMPL} | {ISO_EFFECTIVE} |
| Memory Limits | {MEM_LIMIT} | {MEM_EFFECTIVE} |
| Network Restrictions | {NET_RESTRICT} | {NET_EFFECTIVE} |
| Filesystem Access | {FILE_ACCESS} | {FILE_EFFECTIVE} |
| Syscall Filtering | {SYSCALL_FILT} | {SYSCALL_EFFECTIVE} |
| Resource Quotas | {QUOTAS} | {QUOTAS_EFFECTIVE} |

---

## 6. FFI Boundary Security

### 6.1 {LANGUAGE} Interface

File: `{FFI_FILE}` (`{FFI_SIZE}`)

**Vulnerabilities**:

| Issue | Severity | Description |
|-------|----------|-------------|
| Bounds checking | {BOUNDS_SEVERITY} | {BOUNDS_DESC} |
| Input validation | {INP_VAL_SEVERITY} | {INP_VAL_DESC} |
| Type confusion | {TYPE_SEVERITY} | {TYPE_DESC} |
| Memory safety | {MEM_SEVERITY} | {MEM_DESC} |
| Sanitizers | {SANITIZE_SEVERITY} | {SANITIZE_DESC} |

---

## 7. Security Architecture Issues

### 7.1 Broken Security Model

```
{ARCHITECTURE_DIAGRAM}
```

### 7.2 Kernel Approval Bypass

{KERNEL_BYPASS_DESCRIPTION}

---

## 8. Findings Summary

### 8.1 Critical Vulnerabilities ({CRITICAL_COUNT})

| ID | Vulnerability | Location | Impact |
|----|--------------|----------|--------|
{THREAT_TABLE_ROWS}
|

### 8.2 Recommendations

#### Immediate Actions (P0)

1. **{REC1_TITLE}** - {REC1_DESC}
2. **{REC2_TITLE}** - {REC2_DESC}
3. **{REC3_TITLE}** - {REC3_DESC}
4. **{REC4_TITLE}** - {REC4_DESC}

#### Short-term Actions (P1)

1. {P1_REC1}
2. {P1_REC2}
3. {P1_REC3}
4. {P1_REC4}
5. {P1_REC5}

#### Long-term Actions (P2)

1. {P2_REC1}
2. {P2_REC2}
3. {P2_REC3}
4. {P2_REC4}

---

## 9. Compliance Status

| Standard | Status | Gaps |
|----------|--------|------|
| OWASP Top 10 | {OWASP_STATUS} | {OWASP_GAPS} |
| CWE Top 25 | {CWE_STATUS} | {CWE_GAPS} |
| NIST CSF | {NIST_STATUS} | {NIST_GAPS} |

---

*End of {AUDIT_TITLE} - CONFIDENTIAL*