#!/usr/bin/env python3
"""Offline darksynth music stem renderer for ROOTKIT.

Generates 8 seamless 8-bar (16.000 s exact), 44.1 kHz stereo Ogg Vorbis loops
locked to 120 BPM in A Phrygian (A1 = 55 Hz):
  - audio/music/hub_ambient.ogg
  - audio/music/subnet1_base.ogg
  - audio/music/subnet1_high.ogg
  - audio/music/subnet2_base.ogg
  - audio/music/subnet2_high.ogg
  - audio/music/subnet3_base.ogg
  - audio/music/subnet3_high.ogg
  - audio/music/boss_layer.ogg

Self-contained zero-dependency Python 3 script: compiles an embedded C99 DSP
engine with `cc -O3` in a temporary directory for fast, deterministic rendering,
then encodes each WAV to Ogg Vorbis via `ffmpeg`.
"""

from __future__ import annotations

import argparse
import math
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import wave
from pathlib import Path

STEMS = [
    "hub_ambient",
    "subnet1_base",
    "subnet1_high",
    "subnet2_base",
    "subnet2_high",
    "subnet3_base",
    "subnet3_high",
    "boss_layer",
]

C_DSP_SOURCE = r"""
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define SR 44100
#define BPM 120.0
#define PI 3.14159265358979323846
#define TWO_PI 6.28318530717958647692

#define BAR_SAMPLES 88200       /* 2.000 s at 120 BPM */
#define PREROLL_BARS 2
#define LOOP_BARS 8
#define TOTAL_BARS (PREROLL_BARS + LOOP_BARS)
#define PREROLL_SAMPLES (PREROLL_BARS * BAR_SAMPLES)
#define LOOP_SAMPLES (LOOP_BARS * BAR_SAMPLES)     /* 705600 = 16.000 s exact */
#define TOTAL_SAMPLES (TOTAL_BARS * BAR_SAMPLES)   /* 882000 = 20.000 s exact */
#define MAX_XFADE 1323          /* 30 ms post-loop tail for zero-click wrap */
#define RENDER_SAMPLES (TOTAL_SAMPLES + MAX_XFADE)
#define STEP_SAMPLES 5512.5     /* 1/16 note at 120 BPM */

/* Deterministic xorshift64* PRNG */
typedef struct { uint64_t s; } Rng;

static inline uint64_t rng_next(Rng *r) {
    uint64_t x = r->s;
    x ^= x >> 12;
    x ^= x << 25;
    x ^= x >> 27;
    r->s = x;
    return x * 2685821657736338717ULL;
}

static inline double rng_uni(Rng *r) {
    return (double)(rng_next(r) >> 11) * (1.0 / 9007199254740992.0);
}

static inline double rng_bi(Rng *r) {
    return rng_uni(r) * 2.0 - 1.0;
}

/* Deterministic hash for loop-position-locked initial unison phases */
static inline double phase_hash(uint64_t seed, int bar, int step, int note, int voice) {
    uint64_t x = seed ^ ((uint64_t)(bar + 17) * 0x9e3779b97f4a7c15ULL)
                      ^ ((uint64_t)(step + 31) * 0xbf58476d1ce4e5b9ULL)
                      ^ ((uint64_t)(note + 128) * 0x94d049bb133111ebULL)
                      ^ ((uint64_t)(voice + 3) * 0x517cc1b727220a95ULL);
    x ^= x >> 30; x *= 0xbf58476d1ce4e5b9ULL;
    x ^= x >> 27; x *= 0x94d049bb133111ebULL;
    x ^= x >> 31;
    return (double)(x >> 11) * (1.0 / 9007199254740992.0);
}

static inline double clampd(double x, double lo, double hi) {
    return x < lo ? lo : (x > hi ? hi : x);
}

static inline double semi_hz(double semi) {
    return 55.0 * pow(2.0, semi / 12.0);
}

static inline double soft_sat(double x, double drive) {
    if (drive <= 1.001) return x;
    return tanh(x * drive) / tanh(drive);
}

static inline double asym_sat(double x, double drive) {
    double b = 0.06;
    return (tanh(x * drive + b) - tanh(b)) / tanh(drive);
}

/* PolyBLEP anti-aliasing correction for saw & pulse */
static inline double poly_blep(double t, double dt) {
    if (t < dt) {
        t /= dt;
        return t + t - t * t - 1.0;
    } else if (t > 1.0 - dt) {
        t = (t - 1.0) / dt;
        return t * t + t + t + 1.0;
    }
    return 0.0;
}

static inline double osc_saw(double p, double dt) {
    double v = 2.0 * p - 1.0;
    v -= poly_blep(p, dt);
    return v;
}

static inline double osc_pulse(double p, double dt, double pw) {
    double v = (p < pw) ? 1.0 : -1.0;
    v += poly_blep(p, dt);
    double p2 = p - pw;
    if (p2 < 0.0) p2 += 1.0;
    v -= poly_blep(p2, dt);
    return v;
}

/* 2-pole Chamberlin SVF (2x oversampled for high-Q stability) */
typedef struct {
    double lp, bp, hp;
} SVF;

static inline void svf_init(SVF *f) { f->lp = f->bp = f->hp = 0.0; }

static inline void svf_step(SVF *f, double in, double fc, double q) {
    double fc_c = clampd(fc, 22.0, 16500.0);
    double g = 2.0 * sin(PI * fc_c / (2.0 * (double)SR));
    double damp = 1.0 / clampd(q, 0.5, 9.0);
    for (int k = 0; k < 2; k++) {
        f->hp = in - f->lp - damp * f->bp;
        f->bp += g * f->hp;
        f->lp += g * f->bp;
        if (f->bp > 3.5 || f->bp < -3.5) f->bp = 3.5 * tanh(f->bp / 3.5);
    }
}

/* 2-pole Butterworth biquad (HPF / LPF) */
typedef struct {
    double b0, b1, b2, a1, a2;
    double z1, z2;
} Biquad;

static void biquad_hpf(Biquad *b, double fc, double q) {
    double w0 = TWO_PI * fc / (double)SR;
    double cs = cos(w0), sn = sin(w0);
    double alpha = sn / (2.0 * q);
    double a0 = 1.0 + alpha;
    b->b0 = ((1.0 + cs) * 0.5) / a0;
    b->b1 = -(1.0 + cs) / a0;
    b->b2 = ((1.0 + cs) * 0.5) / a0;
    b->a1 = (-2.0 * cs) / a0;
    b->a2 = (1.0 - alpha) / a0;
    b->z1 = b->z2 = 0.0;
}

static void biquad_lpf(Biquad *b, double fc, double q) {
    double w0 = TWO_PI * fc / (double)SR;
    double cs = cos(w0), sn = sin(w0);
    double alpha = sn / (2.0 * q);
    double a0 = 1.0 + alpha;
    b->b0 = ((1.0 - cs) * 0.5) / a0;
    b->b1 = (1.0 - cs) / a0;
    b->b2 = ((1.0 - cs) * 0.5) / a0;
    b->a1 = (-2.0 * cs) / a0;
    b->a2 = (1.0 - alpha) / a0;
    b->z1 = b->z2 = 0.0;
}

static inline double biquad_proc(Biquad *b, double x) {
    double y = b->b0 * x + b->z1;
    b->z1 = b->b1 * x - b->a1 * y + b->z2;
    b->z2 = b->b2 * x - b->a2 * y;
    return y;
}

/* Stereo Ping-Pong Delay (tempo synced) */
#define PP_MAX 32768
typedef struct {
    double bufL[PP_MAX], bufR[PP_MAX];
    int idx;
    int delayL, delayR;
    double fb;
    double lpL, lpR;
    double hpL, hpR;
} PingPong;

static void pp_init(PingPong *d, int dl, int dr, double fb) {
    memset(d, 0, sizeof(*d));
    d->delayL = dl;
    d->delayR = dr;
    d->fb = fb;
}

static inline void pp_proc(PingPong *d, double inL, double inR, double *outL, double *outR) {
    int rL = (d->idx - d->delayL + PP_MAX) % PP_MAX;
    int rR = (d->idx - d->delayR + PP_MAX) % PP_MAX;
    double tapL = d->bufL[rL];
    double tapR = d->bufR[rR];
    d->lpL += 0.30 * (tapL - d->lpL);
    d->lpR += 0.30 * (tapR - d->lpR);
    d->hpL += 0.045 * (d->lpL - d->hpL);
    d->hpR += 0.045 * (d->lpR - d->hpR);
    double fL = d->lpL - d->hpL;
    double fR = d->lpR - d->hpR;
    d->bufL[d->idx] = inL + fR * d->fb;
    d->bufR[d->idx] = inR + fL * d->fb;
    d->idx = (d->idx + 1) % PP_MAX;
    *outL = fL;
    *outR = fR;
}

/* Stereo Chorus (loop-locked LFO frequency: k / 16.0 Hz) */
#define CH_MAX 2048
typedef struct {
    double bufL[CH_MAX], bufR[CH_MAX];
    int idx;
    double lfo_hz;
    double depth_ms;
    double base_ms;
} StereoChorus;

static void chorus_init(StereoChorus *c, double lfo_hz, double base_ms, double depth_ms) {
    memset(c, 0, sizeof(*c));
    c->lfo_hz = lfo_hz;
    c->base_ms = base_ms;
    c->depth_ms = depth_ms;
}

static inline double read_frac(const double *buf, int mask, int idx, double delay_samp) {
    double pos = (double)idx - delay_samp;
    while (pos < 0.0) pos += (double)(mask + 1);
    int i0 = (int)pos & mask;
    int i1 = (i0 + 1) & mask;
    double frac = pos - floor(pos);
    return buf[i0] * (1.0 - frac) + buf[i1] * frac;
}

static inline void chorus_proc(StereoChorus *c, double t, double inL, double inR,
                               double *outL, double *outR) {
    c->bufL[c->idx] = inL;
    c->bufR[c->idx] = inR;
    double ph = TWO_PI * c->lfo_hz * t;
    double dL = (c->base_ms + c->depth_ms * sin(ph)) * 0.001 * (double)SR;
    double dR = (c->base_ms + c->depth_ms * cos(ph)) * 0.001 * (double)SR;
    *outL = read_frac(c->bufL, CH_MAX - 1, c->idx, dL);
    *outR = read_frac(c->bufR, CH_MAX - 1, c->idx, dR);
    c->idx = (c->idx + 1) & (CH_MAX - 1);
}

/* Algorithmic Stereo Reverb (Freeverb-style 4 combs + 2 allpasses per channel) */
#define MAX_COMB 2200
#define MAX_AP 700
typedef struct {
    double combL[4][MAX_COMB], combR[4][MAX_COMB];
    int cLenL[4], cLenR[4], cIdxL[4], cIdxR[4];
    double cFiltL[4], cFiltR[4];
    double apL[2][MAX_AP], apR[2][MAX_AP];
    int aLenL[2], aLenR[2], aIdxL[2], aIdxR[2];
    double room, damp;
} Reverb;

static void rev_init(Reverb *r, double room, double damp) {
    memset(r, 0, sizeof(*r));
    static const int cl[4] = {1116, 1277, 1422, 1617};
    static const int al[2] = {556, 341};
    for (int i = 0; i < 4; i++) {
        r->cLenL[i] = cl[i];
        r->cLenR[i] = cl[i] + 23;
    }
    for (int i = 0; i < 2; i++) {
        r->aLenL[i] = al[i];
        r->aLenR[i] = al[i] + 23;
    }
    r->room = room;
    r->damp = damp;
}

static inline void rev_proc(Reverb *r, double inL, double inR, double *outL, double *outR) {
    double mono = (inL + inR) * 0.30;
    double sL = 0.0, sR = 0.0;
    for (int i = 0; i < 4; i++) {
        int iL = r->cIdxL[i];
        double oL = r->combL[i][iL];
        r->cFiltL[i] = oL * (1.0 - r->damp) + r->cFiltL[i] * r->damp;
        r->combL[i][iL] = mono + inL * 0.22 + r->cFiltL[i] * r->room;
        r->cIdxL[i] = (iL + 1) % r->cLenL[i];
        sL += oL;

        int iR = r->cIdxR[i];
        double oR = r->combR[i][iR];
        r->cFiltR[i] = oR * (1.0 - r->damp) + r->cFiltR[i] * r->damp;
        r->combR[i][iR] = mono + inR * 0.22 + r->cFiltR[i] * r->room;
        r->cIdxR[i] = (iR + 1) % r->cLenR[i];
        sR += oR;
    }
    sL *= 0.25;
    sR *= 0.25;
    for (int i = 0; i < 2; i++) {
        int iL = r->aIdxL[i];
        double bL = r->apL[i][iL];
        double yL = -sL + bL;
        r->apL[i][iL] = sL + bL * 0.5;
        r->aIdxL[i] = (iL + 1) % r->aLenL[i];
        sL = yL;

        int iR = r->aIdxR[i];
        double bR = r->apR[i][iR];
        double yR = -sR + bR;
        r->apR[i][iR] = sR + bR * 0.5;
        r->aIdxR[i] = (iR + 1) % r->aLenR[i];
        sR = yR;
    }
    *outL = sL;
    *outR = sR;
}

/* Kick-synced sidechain ducking envelope */
typedef struct {
    double env;
    double rel_coeff;
    double depth;
} Sidechain;

static void sc_init(Sidechain *s, double depth, double release_ms) {
    s->env = 0.0;
    s->depth = depth;
    s->rel_coeff = exp(-1.0 / (release_ms * 0.001 * (double)SR));
}

static inline void sc_trig(Sidechain *s, double strength) {
    if (strength > s->env) s->env = strength;
}

static inline double sc_gain(Sidechain *s) {
    double g = 1.0 - s->depth * s->env;
    s->env *= s->rel_coeff;
    return g;
}

/* --- Drum Engine --- */
typedef struct {
    double k_t, k_phase, k_f0, k_f1, k_ptau, k_atau, k_drive, k_vel, k_last, k_declick;
    int k_on;
    double s_t, s_phase, s_vel, s_gate_t, s_body_f0, s_body_f1, s_noise_tau, s_last, s_declick;
    int s_on, s_industrial;
    SVF s_bp;
    double h_t, h_tau, h_vel, h_pan, h_p[6];
    int h_on;
    SVF h_hp, h_bp;
    double m_t, m_f1, m_f2, m_p1, m_p2, m_vel, m_pan, m_tau;
    int m_on;
    SVF m_bp;
    double tom_t, tom_phase, tom_f0, tom_f1, tom_tau, tom_vel, tom_pan, tom_metal, tom_last, tom_declick;
    int tom_on;
    double cr_t, cr_vel;
    int cr_on;
    SVF cr_hp;
    Reverb gate_rev;
    Rng rng;
} Drums;

static void drums_init(Drums *d, uint64_t seed) {
    memset(d, 0, sizeof(*d));
    d->rng.s = seed;
    svf_init(&d->s_bp);
    svf_init(&d->h_hp);
    svf_init(&d->h_bp);
    svf_init(&d->m_bp);
    svf_init(&d->cr_hp);
    rev_init(&d->gate_rev, 0.85, 0.28);
}

static void trig_kick(Drums *d, double vel, double f0, double f1,
                      double ptau, double atau, double drive) {
    if (d->k_on) d->k_declick += d->k_last;
    d->k_on = 1;
    d->k_t = 0.0;
    d->k_phase = 0.0;
    d->k_f0 = f0;
    d->k_f1 = f1;
    d->k_ptau = ptau;
    d->k_atau = atau;
    d->k_drive = drive;
    d->k_vel = vel;
}

static void trig_snare(Drums *d, double vel, int industrial) {
    if (d->s_on) d->s_declick += d->s_last;
    d->s_on = 1;
    d->s_t = 0.0;
    d->s_phase = 0.0;
    d->s_vel = vel;
    d->s_gate_t = 0.0;
    d->s_industrial = industrial;
    d->s_body_f0 = industrial ? 245.0 : 215.0;
    d->s_body_f1 = industrial ? 140.0 : 152.0;
    d->s_noise_tau = industrial ? 0.075 : 0.105;
}

static void trig_hat(Drums *d, double vel, int open, double pan) {
    d->h_on = 1;
    d->h_t = 0.0;
    d->h_tau = open ? 0.180 : 0.028;
    d->h_vel = vel;
    d->h_pan = pan;
}

static void trig_metal(Drums *d, double vel, double f1, double f2, double pan, double tau) {
    d->m_on = 1;
    d->m_t = 0.0;
    d->m_f1 = f1;
    d->m_f2 = f2;
    d->m_p1 = 0.0;
    d->m_p2 = 0.0;
    d->m_vel = vel;
    d->m_pan = pan;
    d->m_tau = tau;
}

static void trig_tom(Drums *d, double vel, double f0, double f1, double tau,
                     double pan, double metal) {
    if (d->tom_on) d->tom_declick += d->tom_last;
    d->tom_on = 1;
    d->tom_t = 0.0;
    d->tom_phase = 0.0;
    d->tom_f0 = f0;
    d->tom_f1 = f1;
    d->tom_tau = tau;
    d->tom_vel = vel;
    d->tom_pan = pan;
    d->tom_metal = metal;
}

static void trig_crash(Drums *d, double vel) {
    d->cr_on = 1;
    d->cr_t = 0.0;
    d->cr_vel = vel;
}

static void drums_step(Drums *d, double *dryL, double *dryR, double *revL, double *revR) {
    double dt = 1.0 / (double)SR;
    double oL = 0.0, oR = 0.0;
    double rL = 0.0, rR = 0.0;

    if (d->k_on) {
        double t = d->k_t;
        double freq = d->k_f1 + (d->k_f0 - d->k_f1) * exp(-t / d->k_ptau);
        d->k_phase += TWO_PI * freq * dt;
        double body = sin(d->k_phase) * exp(-t / d->k_atau);
        double click = sin(TWO_PI * 1850.0 * t) * exp(-t / 0.0020) * 0.44
                     + rng_bi(&d->rng) * exp(-t / 0.0012) * 0.14;
        double att = (t < 0.0010) ? (t / 0.0010) : 1.0;
        double k = soft_sat((body + click) * att, d->k_drive) * d->k_vel;
        d->k_last = k;
        oL += k + d->k_declick;
        oR += k + d->k_declick;
        d->k_declick *= 0.96;
        d->k_t += dt;
        if (t > 0.50) { d->k_on = 0; d->k_last = 0.0; }
    } else if (fabs(d->k_declick) > 1e-6) {
        oL += d->k_declick; oR += d->k_declick;
        d->k_declick *= 0.96;
    }

    double sn_feed_L = 0.0, sn_feed_R = 0.0;
    if (d->s_on) {
        double t = d->s_t;
        double f = d->s_body_f1 + (d->s_body_f0 - d->s_body_f1) * exp(-t / 0.022);
        d->s_phase += TWO_PI * f * dt;
        double body = sin(d->s_phase) * exp(-t / 0.055) * (d->s_industrial ? 0.58 : 0.78);
        double nz = rng_bi(&d->rng);
        double clap_env = exp(-t / d->s_noise_tau);
        if (d->s_industrial) {
            double c = 0.0;
            static const double taps[4] = {0.0, 0.011, 0.022, 0.034};
            for (int i = 0; i < 4; i++) {
                if (t >= taps[i]) {
                    double tt = t - taps[i];
                    c += exp(-tt / (i == 3 ? 0.075 : 0.0065)) * (i == 3 ? 0.75 : 0.50);
                }
            }
            clap_env = c;
            body += sin(TWO_PI * 590.0 * t) * exp(-t / 0.036) * 0.24;
        }
        svf_step(&d->s_bp, nz, d->s_industrial ? 2000.0 : 2600.0, 1.0);
        double snap = (d->s_bp.bp * 0.68 + d->s_bp.hp * 0.24) * clap_env;
        double att = (t < 0.0008) ? (t / 0.0008) : 1.0;
        double sn = tanh((body + snap) * att * d->s_vel * (d->s_industrial ? 1.55 : 1.35)) * 0.54;
        d->s_last = sn;
        oL += sn + d->s_declick;
        oR += sn + d->s_declick;
        d->s_declick *= 0.95;
        sn_feed_L = sn * 1.15;
        sn_feed_R = sn * 1.15;
        if (d->s_industrial) {
            rL += sn * 0.36;
            rR += sn * 0.36;
        }
        d->s_t += dt;
        if (t > 0.34) { d->s_on = 0; d->s_last = 0.0; }
    } else if (fabs(d->s_declick) > 1e-6) {
        oL += d->s_declick; oR += d->s_declick;
        d->s_declick *= 0.95;
    }

    double grL, grR;
    rev_proc(&d->gate_rev, sn_feed_L, sn_feed_R, &grL, &grR);
    if (!d->s_industrial) {
        double gt = d->s_gate_t;
        double gate = 0.0;
        if (gt < 0.145) gate = 1.0;
        else if (gt < 0.185) gate = 1.0 - (gt - 0.145) / 0.040;
        oL += grL * gate * 0.58;
        oR += grR * gate * 0.58;
        d->s_gate_t += dt;
    }

    if (d->h_on) {
        static const double hf[6] = {205.3, 304.4, 369.6, 522.7, 540.0, 800.0};
        double met = 0.0;
        for (int i = 0; i < 6; i++) {
            d->h_p[i] += hf[i] * dt;
            if (d->h_p[i] >= 1.0) d->h_p[i] -= 1.0;
            met += (d->h_p[i] < 0.5) ? 1.0 : -1.0;
        }
        double raw = met * 0.13 + rng_bi(&d->rng) * 0.62;
        svf_step(&d->h_hp, raw, 7200.0, 0.85);
        svf_step(&d->h_bp, d->h_hp.hp, 9800.0, 1.4);
        double env = exp(-d->h_t / d->h_tau);
        double h = (d->h_hp.hp * 0.38 + d->h_bp.bp * 0.58) * env * d->h_vel;
        double pL = sqrt(0.5 * (1.0 - d->h_pan));
        double pR = sqrt(0.5 * (1.0 + d->h_pan));
        oL += h * pL;
        oR += h * pR;
        d->h_t += dt;
        if (d->h_t > d->h_tau * 6.0) d->h_on = 0;
    }

    if (d->m_on) {
        d->m_p1 += TWO_PI * d->m_f1 * dt;
        d->m_p2 += TWO_PI * d->m_f2 * dt;
        double fm = sin(d->m_p1 + 2.5 * sin(d->m_p2) * exp(-d->m_t / 0.014));
        svf_step(&d->m_bp, fm + rng_bi(&d->rng) * 0.12, d->m_f2 * 0.9, 2.4);
        double m = soft_sat(d->m_bp.bp * 1.5, 1.8) * exp(-d->m_t / d->m_tau) * d->m_vel;
        double pL = sqrt(0.5 * (1.0 - d->m_pan));
        double pR = sqrt(0.5 * (1.0 + d->m_pan));
        oL += m * pL;
        oR += m * pR;
        rL += m * pL * 0.34;
        rR += m * pR * 0.34;
        d->m_t += dt;
        if (d->m_t > 0.24) d->m_on = 0;
    }

    if (d->tom_on) {
        double t = d->tom_t;
        double f = d->tom_f1 + (d->tom_f0 - d->tom_f1) * exp(-t / 0.036);
        d->tom_phase += TWO_PI * f * dt;
        double body = sin(d->tom_phase) + 0.22 * sin(2.0 * d->tom_phase)
                    + d->tom_metal * 0.28 * sin(2.76 * d->tom_phase) * exp(-t / 0.042);
        double stick = rng_bi(&d->rng) * exp(-t / 0.0035) * 0.36;
        double att = (t < 0.0012) ? (t / 0.0012) : 1.0;
        double tm = soft_sat((body + stick) * att, 1.85) * exp(-t / d->tom_tau) * d->tom_vel;
        d->tom_last = tm;
        double pL = sqrt(0.5 * (1.0 - d->tom_pan));
        double pR = sqrt(0.5 * (1.0 + d->tom_pan));
        oL += (tm + d->tom_declick) * pL;
        oR += (tm + d->tom_declick) * pR;
        d->tom_declick *= 0.95;
        rL += tm * pL * 0.44;
        rR += tm * pR * 0.44;
        d->tom_t += dt;
        if (t > 0.62) { d->tom_on = 0; d->tom_last = 0.0; }
    }

    if (d->cr_on) {
        double raw = rng_bi(&d->rng);
        svf_step(&d->cr_hp, raw, 4400.0, 0.9);
        double env = exp(-d->cr_t / 0.52) * (1.0 - exp(-d->cr_t / 0.004));
        double c = d->cr_hp.hp * env * d->cr_vel;
        oL += c * 0.72;
        oR += c * 0.96;
        rL += c * 0.40;
        rR += c * 0.40;
        d->cr_t += dt;
        if (d->cr_t > 2.0) d->cr_on = 0;
    }

    *dryL = oL;
    *dryR = oR;
    *revL = rL;
    *revR = rR;
}

/* --- Mono / Acid / Reese Bass Synth (with clean M/S sub-center crossover) --- */
typedef struct {
    double p1, p2, p3, psub;
    double cur_hz, tgt_hz, glide_coeff;
    double env_t, gate_dur, amp_env;
    double accent;
    int active;
    SVF filt;
    Biquad sub_lp;
} BassSynth;

static void bass_init(BassSynth *b) {
    memset(b, 0, sizeof(*b));
    b->cur_hz = 55.0;
    b->tgt_hz = 55.0;
    svf_init(&b->filt);
    biquad_lpf(&b->sub_lp, 160.0, 0.7071);
}

static void bass_note(BassSynth *b, double semi, double dur_s, double accent,
                      int slide, double glide_ms) {
    double hz = semi_hz(semi);
    b->tgt_hz = hz;
    if (!slide || !b->active) {
        b->cur_hz = hz;
        b->env_t = 0.0;
    }
    b->glide_coeff = (glide_ms > 0.1) ? exp(-1.0 / (glide_ms * 0.001 * (double)SR)) : 0.0;
    b->gate_dur = dur_s;
    b->accent = accent;
    b->active = 1;
}

static double bass_step(BassSynth *b, double fc_base, double fc_env, double f_decay,
                        double q, double sub_mix, double detune_cents,
                        double drive, double pw, double *out_low, double *out_hi) {
    if (!b->active && b->amp_env < 1e-5) {
        *out_low = 0.0; *out_hi = 0.0; return 0.0;
    }
    double dt = 1.0 / (double)SR;
    b->cur_hz = b->tgt_hz + (b->cur_hz - b->tgt_hz) * b->glide_coeff;

    double d_ratio = pow(2.0, detune_cents / 1200.0);
    double f1 = b->cur_hz;
    double f2 = b->cur_hz * d_ratio;
    double f3 = b->cur_hz / d_ratio;

    double dt1 = f1 * dt, dt2 = f2 * dt, dt3 = f3 * dt;
    b->p1 += dt1; if (b->p1 >= 1.0) b->p1 -= 1.0;
    b->p2 += dt2; if (b->p2 >= 1.0) b->p2 -= 1.0;
    b->p3 += dt3; if (b->p3 >= 1.0) b->p3 -= 1.0;
    b->psub += f1 * dt; if (b->psub >= 1.0) b->psub -= 1.0;

    double osc;
    if (pw > 0.0) {
        osc = osc_saw(b->p1, dt1) * 0.62 + osc_pulse(b->p2, dt2, pw) * 0.38;
    } else if (detune_cents > 0.5) {
        osc = (osc_saw(b->p1, dt1) + osc_saw(b->p2, dt2) * 0.72 + osc_saw(b->p3, dt3) * 0.72) * 0.44;
    } else {
        osc = osc_saw(b->p1, dt1);
    }

    double fenv = exp(-b->env_t / f_decay);
    double fc = fc_base + fc_env * (0.50 + 0.75 * b->accent) * fenv;
    svf_step(&b->filt, osc, fc, q);

    if (b->env_t < b->gate_dur) {
        b->amp_env += (1.0 - b->amp_env) * 0.045;
    } else {
        b->amp_env *= 0.9960;
        if (b->amp_env < 1e-5) b->active = 0;
    }
    b->env_t += dt;

    double sub = sin(TWO_PI * b->psub) * sub_mix;
    double full = asym_sat(b->filt.lp * (0.78 + 0.30 * b->accent) + sub, drive) * b->amp_env;
    double low = biquad_proc(&b->sub_lp, full);
    *out_low = low;
    *out_hi = full - low;
    return full;
}

/* --- 7-Voice Stereo Supersaw / Analog Brass Poly Synth --- */
#define PAD_POLY 10
typedef struct {
    double ph[7];
    double hz;
    double t, dur;
    double vel;
    int on;
    SVF fL, fR;
} PadVoice;

typedef struct {
    PadVoice v[PAD_POLY];
    int next;
    uint64_t seed;
} PadSynth;

static void pad_init(PadSynth *p, uint64_t seed) {
    memset(p, 0, sizeof(*p));
    p->seed = seed;
}

static void pad_trig(PadSynth *p, int lb, int step, double semi, double dur_s, double vel) {
    PadVoice *v = &p->v[p->next];
    p->next = (p->next + 1) % PAD_POLY;
    v->hz = semi_hz(semi);
    for (int i = 0; i < 7; i++) v->ph[i] = phase_hash(p->seed, lb, step, (int)lrint(semi), i);
    v->t = 0.0;
    v->dur = dur_s;
    v->vel = vel;
    v->on = 1;
    svf_init(&v->fL);
    svf_init(&v->fR);
}

static void pad_step(PadSynth *p, double attack, double release, double detune_cents,
                     double fc_base, double fc_peak, double f_att, double q,
                     double drive, double *outL, double *outR) {
    static const double det[7] = {-1.0, -0.62, -0.27, 0.0, 0.28, 0.64, 1.0};
    static const double pan[7] = {-0.92, 0.80, -0.52, 0.0, 0.52, -0.80, 0.92};
    double dt = 1.0 / (double)SR;
    double sumL = 0.0, sumR = 0.0;

    for (int i = 0; i < PAD_POLY; i++) {
        PadVoice *v = &p->v[i];
        if (!v->on) continue;
        double env;
        if (v->t < attack) {
            env = v->t / attack;
        } else if (v->t < v->dur) {
            env = 1.0;
        } else {
            double rt = v->t - v->dur;
            if (rt >= release) { v->on = 0; continue; }
            env = 1.0 - rt / release;
            env = env * env;
        }
        double sL = 0.0, sR = 0.0;
        for (int k = 0; k < 7; k++) {
            double f = v->hz * pow(2.0, det[k] * detune_cents / 1200.0);
            double d = f * dt;
            v->ph[k] += d;
            if (v->ph[k] >= 1.0) v->ph[k] -= 1.0;
            double osc = osc_saw(v->ph[k], d);
            sL += osc * (0.5 - 0.5 * pan[k]);
            sR += osc * (0.5 + 0.5 * pan[k]);
        }
        sL *= 0.24;
        sR *= 0.24;
        double fenv = (f_att > 0.001)
            ? (1.0 - exp(-v->t / f_att)) * exp(-fmax(0.0, v->t - v->dur) / (release + 0.1))
            : exp(-v->t / 0.45);
        double fc = fc_base + fc_peak * fenv;
        svf_step(&v->fL, sL, fc, q);
        svf_step(&v->fR, sR, fc * 1.04, q);
        sumL += soft_sat(v->fL.lp, drive) * env * v->vel;
        sumR += soft_sat(v->fR.lp, drive) * env * v->vel;
        v->t += dt;
    }
    *outL = sumL;
    *outR = sumR;
}

/* --- 5-Voice Unison Lead / Arp Poly Synth --- */
#define LEAD_POLY 6
typedef struct {
    double ph[5];
    double hz;
    double t, dur, vel, pan;
    int on;
    SVF fL, fR;
} LeadVoice;

typedef struct {
    LeadVoice v[LEAD_POLY];
    int next;
    uint64_t seed;
} LeadSynth;

static void lead_init(LeadSynth *l, uint64_t seed) {
    memset(l, 0, sizeof(*l));
    l->seed = seed;
}

static void lead_trig(LeadSynth *l, int lb, int step, double semi, double dur_s,
                      double vel, double pan) {
    LeadVoice *v = &l->v[l->next];
    l->next = (l->next + 1) % LEAD_POLY;
    v->hz = semi_hz(semi);
    for (int i = 0; i < 5; i++) v->ph[i] = phase_hash(l->seed, lb, step, (int)lrint(semi), i);
    v->t = 0.0;
    v->dur = dur_s;
    v->vel = vel;
    v->pan = pan;
    v->on = 1;
    svf_init(&v->fL);
    svf_init(&v->fR);
}

static void lead_step(LeadSynth *l, double attack, double decay, double sustain,
                      double release, double detune_cents, double fc_base, double fc_env,
                      double f_dec, double q, double drive, double sq_mix,
                      double vib_hz, double vib_cents, double t_global,
                      double *outL, double *outR) {
    static const double det[5] = {-1.0, -0.45, 0.0, 0.46, 1.0};
    static const double sp[5]  = {-0.80, 0.50, 0.0, -0.50, 0.80};
    double dt = 1.0 / (double)SR;
    double vib = (vib_cents > 0.0) ? pow(2.0, (vib_cents * sin(TWO_PI * vib_hz * t_global)) / 1200.0) : 1.0;
    double sumL = 0.0, sumR = 0.0;

    for (int i = 0; i < LEAD_POLY; i++) {
        LeadVoice *v = &l->v[i];
        if (!v->on) continue;
        double env;
        if (v->t < attack) {
            env = v->t / attack;
        } else if (v->t < v->dur) {
            env = sustain + (1.0 - sustain) * exp(-(v->t - attack) / decay);
        } else {
            double rt = v->t - v->dur;
            if (rt >= release) { v->on = 0; continue; }
            double end_lvl = sustain + (1.0 - sustain) * exp(-fmax(0.0, v->dur - attack) / decay);
            env = end_lvl * exp(-rt / (release * 0.35));
        }
        double sL = 0.0, sR = 0.0;
        for (int k = 0; k < 5; k++) {
            double f = v->hz * vib * pow(2.0, det[k] * detune_cents / 1200.0);
            double d = f * dt;
            v->ph[k] += d;
            if (v->ph[k] >= 1.0) v->ph[k] -= 1.0;
            double o = osc_saw(v->ph[k], d) * (1.0 - sq_mix)
                     + osc_pulse(v->ph[k], d, 0.36) * sq_mix;
            double p = clampd(v->pan + sp[k] * 0.58, -1.0, 1.0);
            sL += o * (0.5 - 0.5 * p);
            sR += o * (0.5 + 0.5 * p);
        }
        sL *= 0.28;
        sR *= 0.28;
        double fc = fc_base + fc_env * exp(-v->t / f_dec);
        svf_step(&v->fL, sL, fc, q);
        svf_step(&v->fR, sR, fc * 1.03, q);
        sumL += asym_sat(v->fL.lp, drive) * env * v->vel;
        sumR += asym_sat(v->fR.lp, drive) * env * v->vel;
        v->t += dt;
    }
    *outL = sumL;
    *outR = sumR;
}

/* Shared 8-bar A Phrygian progression:
 * Bars 0..3: i (A) - i (A) - VI (F) - v (E)
 * Bars 4..7: i (A) - i (A) - VI (F) - bII (Bb)
 */
static const int BAR_ROOT_BASS[8] = { 0, 0, -4, -5, 0, 0, -4, 1 };
static const int BAR_CHORDS[8][4] = {
    { 12, 15, 19, 24 },
    { 12, 15, 19, 22 },
    {  8, 12, 15, 19 },
    {  7, 10, 12, 19 },
    { 12, 15, 19, 24 },
    { 12, 15, 19, 25 },
    {  8, 12, 15, 20 },
    { 13, 17, 20, 25 },
};

static inline int map_loop_bar(int abs_bar) {
    return (abs_bar + 6) % 8;
}

/* Master, apply seamless wrap crossfade, normalize to -1.5 dBFS, write stereo WAV */
static int master_and_write_wav(const char *path, double *bufL, double *bufR,
                                int apply_hpf_180, double master_drive,
                                double tape_lpf_hz, int xfade_samples,
                                uint64_t dither_seed) {
    Biquad dcL, dcR, lpL, lpR;
    biquad_hpf(&dcL, 22.0, 0.7071);
    biquad_hpf(&dcR, 22.0, 0.7071);
    biquad_lpf(&lpL, tape_lpf_hz, 0.7071);
    biquad_lpf(&lpR, tape_lpf_hz, 0.7071);

    /* 4-pole 185 Hz Butterworth HPF for high-threat stems (clean sub-bass floor) */
    Biquad hp1L, hp1R, hp2L, hp2R;
    biquad_hpf(&hp1L, 185.0, 0.5412);
    biquad_hpf(&hp1R, 185.0, 0.5412);
    biquad_hpf(&hp2L, 185.0, 1.3066);
    biquad_hpf(&hp2R, 185.0, 1.3066);

    for (int i = 0; i < RENDER_SAMPLES; i++) {
        double l = biquad_proc(&dcL, bufL[i]);
        double r = biquad_proc(&dcR, bufR[i]);
        if (apply_hpf_180) {
            l = biquad_proc(&hp2L, biquad_proc(&hp1L, l));
            r = biquad_proc(&hp2R, biquad_proc(&hp1R, r));
        }
        /* Analog tape top-end polish (removes harsh ultrasonic fizz) */
        l = biquad_proc(&lpL, l);
        r = biquad_proc(&lpR, r);
        /* Gentle console saturation — preserves punchy dynamics */
        bufL[i] = soft_sat(l, master_drive);
        bufR[i] = soft_sat(r, master_drive);
    }

    double *L = bufL + PREROLL_SAMPLES;
    double *R = bufR + PREROLL_SAMPLES;
    double *tailL = bufL + TOTAL_SAMPLES;
    double *tailR = bufR + TOTAL_SAMPLES;

    /* Raised-cosine wrap crossfade: tail after loop end seamlessly becomes sample 0 */
    for (int k = 0; k < xfade_samples; k++) {
        double w = 0.5 - 0.5 * cos(PI * (double)k / (double)xfade_samples);
        L[k] = tailL[k] * (1.0 - w) + L[k] * w;
        R[k] = tailR[k] * (1.0 - w) + R[k] * w;
    }

    /* Transparent peak-taming bus clipper + limiter on high-crest stems so
     * sub-millisecond snare/hat spikes never push the supersaw lead 7 dB too quiet. */
    if (apply_hpf_180) {
        double sum_sq = 0.0;
        for (int i = 0; i < LOOP_SAMPLES; i++) {
            sum_sq += 0.5 * (L[i] * L[i] + R[i] * R[i]);
        }
        double rms = sqrt(sum_sq / (double)LOOP_SAMPLES);
        double ceil_v = rms * 4.2; /* ~12.5 dB crest target -> punchy, never squashed */
        for (int i = 0; i < LOOP_SAMPLES; i++) {
            L[i] = ceil_v * tanh(L[i] / ceil_v);
            R[i] = ceil_v * tanh(R[i] / ceil_v);
        }
    }

    /* Peak normalize to -1.5 dBFS (0.841395) — zero clipping, true dynamic punch */
    double peak = 1e-9;
    for (int i = 0; i < LOOP_SAMPLES; i++) {
        double a = fabs(L[i]); if (a > peak) peak = a;
        a = fabs(R[i]); if (a > peak) peak = a;
    }
    double target = pow(10.0, -1.5 / 20.0);
    double gain = target / peak;

    FILE *f = fopen(path, "wb");
    if (!f) { perror("fopen"); return 1; }

    uint32_t data_bytes = (uint32_t)(LOOP_SAMPLES * 4);
    uint32_t riff_size = 36 + data_bytes;
    uint16_t fmt_pcm = 1, ch = 2, align = 4, bits = 16;
    uint32_t fmt_size = 16, sr = SR, byte_rate = SR * 4;

    fwrite("RIFF", 1, 4, f); fwrite(&riff_size, 4, 1, f);
    fwrite("WAVE", 1, 4, f);
    fwrite("fmt ", 1, 4, f); fwrite(&fmt_size, 4, 1, f);
    fwrite(&fmt_pcm, 2, 1, f); fwrite(&ch, 2, 1, f);
    fwrite(&sr, 4, 1, f); fwrite(&byte_rate, 4, 1, f);
    fwrite(&align, 2, 1, f); fwrite(&bits, 2, 1, f);
    fwrite("data", 1, 4, f); fwrite(&data_bytes, 4, 1, f);

    Rng drng = { dither_seed };
    int16_t *pcm = (int16_t *)malloc((size_t)LOOP_SAMPLES * 2 * sizeof(int16_t));
    if (!pcm) { fclose(f); return 1; }

    for (int i = 0; i < LOOP_SAMPLES; i++) {
        double sL = clampd(L[i] * gain, -0.999, 0.999) * 32767.0;
        double sR = clampd(R[i] * gain, -0.999, 0.999) * 32767.0;
        double d1 = (rng_uni(&drng) - rng_uni(&drng)) * 0.5;
        double d2 = (rng_uni(&drng) - rng_uni(&drng)) * 0.5;
        long qL = lrint(sL + d1);
        long qR = lrint(sR + d2);
        if (qL > 32767) qL = 32767; else if (qL < -32767) qL = -32767;
        if (qR > 32767) qR = 32767; else if (qR < -32767) qR = -32767;
        pcm[i * 2 + 0] = (int16_t)qL;
        pcm[i * 2 + 1] = (int16_t)qR;
    }
    fwrite(pcm, sizeof(int16_t), (size_t)LOOP_SAMPLES * 2, f);
    free(pcm);
    fclose(f);
    return 0;
}

/* ============================================================================
 * STEM 0: hub_ambient — Deep A1 sub-drone, resonant stereo pad, echoing arp
 * ============================================================================ */
static void render_hub_ambient(double *bufL, double *bufR) {
    PadSynth pad; pad_init(&pad, 1001ULL);
    LeadSynth arp; lead_init(&arp, 1002ULL);
    StereoChorus chor; chorus_init(&chor, 0.125, 11.5, 4.8);
    PingPong pp; pp_init(&pp, 16538, 22050, 0.56);
    Reverb rev; rev_init(&rev, 0.90, 0.34);
    SVF subF; svf_init(&subF);
    SVF airF; svf_init(&airF);
    Rng rng = { 1003ULL };

    double sub_p1 = 0.0, sub_p2 = 0.0, sub_hz = 55.0, sub_tgt = 55.0;
    static const int arp_pat[8][16] = {
        { 36,-99,-99, 43,-99,-99, 39,-99, -99,-99, 43,-99, 44,-99,-99,-99 },
        { 36,-99,-99, 39,-99,-99, 37,-99, -99,-99, 36,-99,-99,-99, 34,-99 },
        { 32,-99,-99, 36,-99,-99, 39,-99, -99,-99, 43,-99,-99,-99, 39,-99 },
        { 31,-99,-99, 34,-99,-99, 36,-99, -99,-99, 43,-99,-99,-99, 39,-99 },
        { 36,-99,-99, 43,-99,-99, 44,-99, -99,-99, 43,-99, 39,-99,-99,-99 },
        { 36,-99,-99, 37,-99,-99, 43,-99, -99,-99, 44,-99,-99,-99, 43,-99 },
        { 32,-99,-99, 39,-99,-99, 44,-99, -99,-99, 43,-99, 39,-99,-99,-99 },
        { 37,-99,-99, 41,-99,-99, 44,-99, -99,-99, 41,-99, 37,-99,-99,-99 },
    };

    int next_step = 0;
    for (int i = 0; i < RENDER_SAMPLES; i++) {
        double t = (double)i / (double)SR;
        while ((double)i >= next_step * STEP_SAMPLES) {
            int abs_bar = next_step / 16;
            int step = next_step % 16;
            int lb = map_loop_bar(abs_bar);
            if (step == 0) {
                sub_tgt = semi_hz((double)BAR_ROOT_BASS[lb]);
                for (int c = 0; c < 4; c++) {
                    pad_trig(&pad, lb, step, (double)BAR_CHORDS[lb][c], 1.92, 0.24);
                }
            }
            int note = arp_pat[lb][step];
            if (note > -50) {
                double pan = ((step % 4) < 2) ? -0.48 : 0.48;
                lead_trig(&arp, lb, step, (double)note, 0.20, 0.28, pan);
            }
            next_step++;
        }

        sub_hz += (sub_tgt - sub_hz) * 0.00030;
        double dt = 1.0 / (double)SR;
        sub_p1 += sub_hz * dt; if (sub_p1 >= 1.0) sub_p1 -= 1.0;
        sub_p2 += (sub_hz * 1.0025) * dt; if (sub_p2 >= 1.0) sub_p2 -= 1.0;
        double sub_raw = sin(TWO_PI * sub_p1) * 0.72 + osc_saw(sub_p2, sub_hz * dt) * 0.24;
        double sub_fc = 140.0 + 48.0 * sin(TWO_PI * 0.125 * t);
        svf_step(&subF, sub_raw, sub_fc, 1.25);
        double sub_out = subF.lp * 0.18;

        double pad_fc = 340.0 + 460.0 * (0.5 - 0.5 * cos(TWO_PI * 0.0625 * t))
                      + 140.0 * (0.5 + 0.5 * sin(TWO_PI * 0.25 * t));
        double pL, pR;
        pad_step(&pad, 0.44, 0.78, 22.0, pad_fc, 380.0, 0.55, 2.3, 1.15, &pL, &pR);

        double cL, cR;
        chorus_proc(&chor, t, pL, pR, &cL, &cR);
        pL = pL * 0.58 + cL * 0.58;
        pR = pR * 0.58 + cR * 0.58;

        double aL, aR;
        lead_step(&arp, 0.006, 0.14, 0.12, 0.28, 9.0, 900.0, 2200.0, 0.13, 2.0,
                  1.12, 0.55, 0.0, 0.0, t, &aL, &aR);
        double dL, dR;
        pp_proc(&pp, aL * 0.78, aR * 0.78, &dL, &dR);

        double rvL, rvR;
        rev_proc(&rev, pL * 0.48 + (aL + dL) * 0.70,
                       pR * 0.48 + (aR + dR) * 0.70, &rvL, &rvR);

        svf_step(&airF, rng_bi(&rng), 3800.0, 1.4);
        double air_pan = 0.5 + 0.42 * sin(TWO_PI * 0.125 * t);
        double air = airF.bp * 0.008;

        bufL[i] = sub_out + pL * 0.44 + aL * 0.26 + dL * 0.34 + rvL * 0.42 + air * (1.0 - air_pan);
        bufR[i] = sub_out + pR * 0.44 + aR * 0.26 + dR * 0.34 + rvR * 0.42 + air * air_pan;
    }
}

/* ============================================================================
 * STEM 1: subnet1_base (EDGE) — Driving 16th sidechain bass, 4/4 kick, hats, pad
 * ============================================================================ */
static void render_subnet1_base(double *bufL, double *bufR) {
    Drums dr; drums_init(&dr, 2001ULL);
    BassSynth bass; bass_init(&bass);
    PadSynth pad; pad_init(&pad, 2002ULL);
    Sidechain sc; sc_init(&sc, 0.78, 175.0);
    StereoChorus bchor; chorus_init(&bchor, 0.25, 10.0, 4.0);
    StereoChorus pchor; chorus_init(&pchor, 0.125, 12.0, 4.5);
    Reverb rev; rev_init(&rev, 0.78, 0.42);

    static const int b_off[16] = { 0, 0, 12, 0,  0, 0, 12, 0,  0, 0, 12, 0,  0, 12, 0, 12 };
    static const double b_acc[16] = { 1.0, 0.32, 0.85, 0.42, 0.90, 0.32, 0.85, 0.48,
                                      1.0, 0.32, 0.85, 0.42, 0.90, 0.80, 0.52, 0.75 };
    static const double h_vel[16] = { 0.14, 0.09, 0.42, 0.12, 0.14, 0.09, 0.44, 0.14,
                                      0.14, 0.09, 0.42, 0.12, 0.14, 0.11, 0.46, 0.18 };

    int next_step = 0;
    for (int i = 0; i < RENDER_SAMPLES; i++) {
        double t = (double)i / (double)SR;
        while ((double)i >= next_step * STEP_SAMPLES) {
            int abs_bar = next_step / 16;
            int step = next_step % 16;
            int lb = map_loop_bar(abs_bar);
            int root = BAR_ROOT_BASS[lb];

            if (step % 4 == 0) {
                trig_kick(&dr, 0.88, 155.0, 48.0, 0.024, 0.165, 1.55);
                sc_trig(&sc, 1.0);
            } else if (lb == 7 && step == 15) {
                trig_kick(&dr, 0.55, 145.0, 48.0, 0.020, 0.11, 1.45);
                sc_trig(&sc, 0.55);
            }

            int note = root + b_off[step];
            if (lb == 3 && step >= 14) note = (step == 14) ? -2 : -5;
            if (lb == 7 && step >= 14) note = (step == 14) ? 13 : 1;
            bass_note(&bass, (double)note, 0.092, b_acc[step], 0, 0.0);

            int open_h = ((lb % 2 == 1) && step == 14);
            double hpan = (step % 2 == 0) ? -0.45 : 0.45;
            trig_hat(&dr, h_vel[step] * (open_h ? 1.10 : 0.85), open_h, hpan);

            if (step == 0) {
                for (int c = 0; c < 4; c++) {
                    pad_trig(&pad, lb, step, (double)BAR_CHORDS[lb][c], 1.90, 0.24);
                }
            }
            next_step++;
        }

        double dryL, dryR, drRevL, drRevR;
        drums_step(&dr, &dryL, &dryR, &drRevL, &drRevR);
        double scg = sc_gain(&sc);

        double b_fc_mod = 195.0 + 85.0 * (0.5 - 0.5 * cos(TWO_PI * 0.0625 * t));
        double b_low, b_hi;
        bass_step(&bass, b_fc_mod, 1700.0, 0.068, 2.6, 0.42, 8.0, 1.65, 0.0, &b_low, &b_hi);
        double bcL, bcR;
        chorus_proc(&bchor, t, b_hi, b_hi, &bcL, &bcR);
        /* Keep sub-160 Hz dead center; widen upper bass harmonics */
        double bL = (b_low + b_hi * 0.65 + bcL * 0.55) * 0.46;
        double bR = (b_low + b_hi * 0.65 + bcR * 0.55) * 0.46;

        double pL, pR;
        double p_fc = 480.0 + 360.0 * (0.5 - 0.5 * cos(TWO_PI * 0.125 * t));
        pad_step(&pad, 0.16, 0.42, 20.0, p_fc, 440.0, 0.28, 2.0, 1.2, &pL, &pR);
        double pcL, pcR;
        chorus_proc(&pchor, t, pL, pR, &pcL, &pcR);
        pL = pL * 0.60 + pcL * 0.55;
        pR = pR * 0.60 + pcR * 0.55;

        double rvL, rvR;
        rev_proc(&rev, pL * 0.48 + drRevL, pR * 0.48 + drRevR, &rvL, &rvR);

        double pumpedL = (bL + pL * 0.40 + rvL * 0.28) * scg;
        double pumpedR = (bR + pR * 0.40 + rvR * 0.28) * scg;

        bufL[i] = dryL * 0.68 + pumpedL;
        bufR[i] = dryR * 0.68 + pumpedR;
    }
}

/* ============================================================================
 * STEM 2: subnet1_high (EDGE High-Threat) — Gated 80s snare, saw lead, 16th arp
 * ============================================================================ */
static void render_subnet1_high(double *bufL, double *bufR) {
    Drums dr; drums_init(&dr, 3001ULL);
    LeadSynth lead; lead_init(&lead, 3002ULL);
    LeadSynth arp; lead_init(&arp, 3003ULL);
    Sidechain sc; sc_init(&sc, 0.50, 160.0);
    PingPong pp; pp_init(&pp, 16538, 16538, 0.36);
    Reverb rev; rev_init(&rev, 0.74, 0.38);

    static const int riff[8][16] = {
        { 24,-99, 27,-99, 31,-99, 32, 31, -99, 27,-99, 25, 24,-99,-99,-99 },
        { 24,-99, 27,-99, 31,-99, 34, 32, -99, 31,-99, 27, 25,-99, 24,-99 },
        { 32,-99, 31,-99, 27,-99, 24,-99,  32,-99, 36,-99, 31,-99, 27,-99 },
        { 31,-99,-99, 34, 31,-99, 27,-99,  25,-99, 24,-99, 22, 24, 25, 27 },
        { 36,-99, 39,-99, 43,-99, 44, 43, -99, 39,-99, 37, 36,-99,-99,-99 },
        { 36,-99, 37,-99, 39,-99, 43,-99,  44,-99, 43, 39, 37,-99, 36,-99 },
        { 32,-99, 36,-99, 39,-99, 44,-99,  43,-99, 39,-99, 36,-99, 32,-99 },
        { 37,-99, 37,-99, 41,-99, 44,-99,  43, 41, 37,-99, 36,-99, 37,-99 },
    };
    static const int arp_idx[16] = { 0,1,2,3, 2,1,2,3, 0,2,3,1, 2,3,1,2 };

    int next_step = 0;
    for (int i = 0; i < RENDER_SAMPLES; i++) {
        double t = (double)i / (double)SR;
        while ((double)i >= next_step * STEP_SAMPLES) {
            int abs_bar = next_step / 16;
            int step = next_step % 16;
            int lb = map_loop_bar(abs_bar);

            if (step % 4 == 0) sc_trig(&sc, 1.0);

            if (step == 4 || step == 12) {
                trig_snare(&dr, 0.88, 0);
            } else if ((lb == 3 || lb == 7) && (step == 14 || step == 15)) {
                trig_snare(&dr, step == 14 ? 0.62 : 0.82, 0);
            }

            double hv = (step % 4 == 2) ? 0.32 : ((step % 2 == 1) ? 0.18 : 0.11);
            trig_hat(&dr, hv, (step == 14 && lb % 2 == 0), (step % 2) ? 0.42 : -0.42);

            int n = riff[lb][step];
            if (n > -50) {
                double dur = (step == 12 && lb % 4 == 0) ? 0.34 : 0.18;
                lead_trig(&lead, lb, step, (double)n, dur, 0.56, (step % 4 < 2) ? -0.22 : 0.22);
            }

            int an = BAR_CHORDS[lb][arp_idx[step]] + 12;
            double apan = ((step % 4) - 1.5) * 0.42;
            lead_trig(&arp, lb, step, (double)an, 0.072, 0.22, apan);

            next_step++;
        }

        double dryL, dryR, drRevL, drRevR;
        drums_step(&dr, &dryL, &dryR, &drRevL, &drRevR);
        double scg = sc_gain(&sc);

        double lL, lR;
        lead_step(&lead, 0.005, 0.12, 0.58, 0.14, 19.0, 920.0, 2600.0, 0.11, 2.5,
                  1.75, 0.15, 0.5, 5.5, t, &lL, &lR);

        double aL, aR;
        lead_step(&arp, 0.002, 0.055, 0.20, 0.06, 11.0, 820.0, 2000.0, 0.055, 2.1,
                  1.35, 0.42, 0.0, 0.0, t, &aL, &aR);

        double dL, dR;
        pp_proc(&pp, lL * 0.55 + aL * 0.22, lR * 0.55 + aR * 0.22, &dL, &dR);

        double rvL, rvR;
        rev_proc(&rev, (lL + dL) * 0.36 + drRevL, (lR + dR) * 0.36 + drRevR, &rvL, &rvR);

        bufL[i] = dryL * 0.72 + (lL * 0.88 + aL * 0.46 + dL * 0.44 + rvL * 0.38) * scg;
        bufR[i] = dryR * 0.72 + (lR * 0.88 + aR * 0.46 + dR * 0.44 + rvR * 0.38) * scg;
    }
}

/* ============================================================================
 * STEM 3: subnet2_base (RELAY) — Syncopated 303 acid bass, broken-beat kick, metal
 * ============================================================================ */
static void render_subnet2_base(double *bufL, double *bufR) {
    Drums dr; drums_init(&dr, 4001ULL);
    BassSynth acid; bass_init(&acid);
    PadSynth drone; pad_init(&drone, 4002ULL);
    Sidechain sc; sc_init(&sc, 0.72, 145.0);
    StereoChorus achor; chorus_init(&achor, 0.25, 8.5, 3.8);
    PingPong pp; pp_init(&pp, 11025, 16538, 0.42);
    Reverb rev; rev_init(&rev, 0.68, 0.48);

    static const int kick_p[2][16] = {
        { 1,0,0,1, 0,0,1,0, 0,0,1,0, 1,0,0,0 },
        { 1,0,0,0, 1,0,0,1, 0,0,1,0, 0,0,1,0 },
    };
    static const int acid_n[16] = { 0, 0, 12, 0,  1, 0, 12, 7,  0, 12, 3, 0,  12, 13, 12, 7 };
    static const int acid_a[16] = { 1, 0,  1, 0,  1, 0,  0, 1,  1,  0, 1, 0,   1,  1,  0, 1 };
    static const int acid_s[16] = { 0, 0,  1, 0,  0, 1,  0, 0,  0,  1, 0, 0,   0,  1,  1, 0 };

    int next_step = 0;
    for (int i = 0; i < RENDER_SAMPLES; i++) {
        double t = (double)i / (double)SR;
        while ((double)i >= next_step * STEP_SAMPLES) {
            int abs_bar = next_step / 16;
            int step = next_step % 16;
            int lb = map_loop_bar(abs_bar);
            int root = BAR_ROOT_BASS[lb];

            if (kick_p[lb % 2][step]) {
                trig_kick(&dr, (step == 0) ? 0.90 : 0.78, 170.0, 46.0, 0.019, 0.135, 1.85);
                sc_trig(&sc, (step == 0) ? 1.0 : 0.85);
            }

            int off = acid_n[step];
            if (lb == 7 && step >= 12) off = (step == 12) ? 12 : ((step == 14) ? 0 : 12);
            double acc = acid_a[step] ? 1.0 : 0.24;
            bass_note(&acid, (double)(root + off), acid_s[step] ? 0.132 : 0.085,
                      acc, acid_s[step], acid_s[step] ? 38.0 : 0.0);

            if (step == 2 || step == 5 || step == 8 || step == 11 || step == 14) {
                double f1 = (step % 4 == 2) ? 460.0 : 690.0;
                double f2 = (step % 4 == 2) ? 1420.0 : 2280.0;
                double pan = (step % 2 == 0) ? -0.78 : 0.78;
                trig_metal(&dr, (step == 8) ? 0.42 : 0.30, f1, f2, pan, 0.042);
            }
            if (step % 2 == 1) {
                trig_hat(&dr, (step == 7 || step == 15) ? 0.32 : 0.15,
                         (step == 15 && lb % 2 == 1), (step % 4 == 1) ? -0.52 : 0.52);
            }

            if (step == 0) {
                pad_trig(&drone, lb, step, (double)BAR_CHORDS[lb][0], 1.88, 0.25);
                pad_trig(&drone, lb, step, (double)BAR_CHORDS[lb][2], 1.88, 0.22);
                pad_trig(&drone, lb, step, (double)BAR_CHORDS[lb][3], 1.88, 0.18);
            }
            next_step++;
        }

        double dryL, dryR, drRevL, drRevR;
        drums_step(&dr, &dryL, &dryR, &drRevL, &drRevR);
        double scg = sc_gain(&sc);

        double sweep = 0.5 - 0.5 * cos(TWO_PI * 0.0625 * t);
        double fc_base = 220.0 + 380.0 * sweep;
        double q_acid  = 5.4 + 2.2 * (0.5 + 0.5 * sin(TWO_PI * 0.125 * t));
        double a_low, a_hi;
        bass_step(&acid, fc_base, 2600.0, 0.066, q_acid, 0.34, 0.0, 2.05, 0.42, &a_low, &a_hi);
        double acL, acR;
        chorus_proc(&achor, t, a_hi, a_hi, &acL, &acR);
        double aL = (a_low + a_hi * 0.62 + acL * 0.56) * 0.48;
        double aR = (a_low + a_hi * 0.62 + acR * 0.56) * 0.48;

        double dL, dR;
        pp_proc(&pp, a_hi * 0.38, a_hi * 0.14, &dL, &dR);

        double pL, pR;
        pad_step(&drone, 0.14, 0.38, 25.0, 420.0, 290.0, 0.24, 2.4, 1.5, &pL, &pR);

        double rvL, rvR;
        rev_proc(&rev, drRevL + pL * 0.42 + dL * 0.25, drRevR + pR * 0.42 + dR * 0.25, &rvL, &rvR);

        bufL[i] = dryL * 0.70 + (aL + dL * 0.34 + pL * 0.34 + rvL * 0.28) * scg;
        bufR[i] = dryR * 0.70 + (aR + dR * 0.34 + pR * 0.34 + rvR * 0.28) * scg;
    }
}

/* ============================================================================
 * STEM 4: subnet2_high (RELAY High-Threat) — Double-time hats, industrial clap, octave lead
 * ============================================================================ */
static void render_subnet2_high(double *bufL, double *bufR) {
    Drums dr; drums_init(&dr, 5001ULL);
    LeadSynth lead; lead_init(&lead, 5002ULL);
    Sidechain sc; sc_init(&sc, 0.48, 135.0);
    PingPong pp; pp_init(&pp, 16538, 11025, 0.42);
    Reverb rev; rev_init(&rev, 0.64, 0.46);

    static const int kick_p[2][16] = {
        { 1,0,0,1, 0,0,1,0, 0,0,1,0, 1,0,0,0 },
        { 1,0,0,0, 1,0,0,1, 0,0,1,0, 0,0,1,0 },
    };
    static const int oct_lead[8][16] = {
        { 24, 36,-99, 25, 37,-99, 24, 36,  31, 43,-99, 27, 39,-99, 25, 37 },
        { 24, 36, 31, 43,-99, 32, 44, 31,  27, 39,-99, 25, 37, 24, 36,-99 },
        { 20, 32,-99, 24, 36,-99, 27, 39,  32, 44,-99, 31, 43, 27, 39,-99 },
        { 19, 31,-99, 22, 34,-99, 24, 36,  31, 43, 34, 46, 31, 43, 25, 37 },
        { 24, 36, 24, 36, 31, 43,-99, 32,  44,-99, 31, 43, 27, 39, 25, 37 },
        { 24, 36,-99, 25, 37, 27, 39,-99,  31, 43, 32, 44, 36, 48,-99, 37 },
        { 20, 32, 24, 36, 27, 39, 32, 44,  31, 43,-99, 27, 39, 24, 36,-99 },
        { 25, 37, 25, 37, 29, 41, 32, 44,  37, 49, 32, 44, 29, 41, 25, 37 },
    };

    int next_sub = 0;
    for (int i = 0; i < RENDER_SAMPLES; i++) {
        double t = (double)i / (double)SR;
        while ((double)i >= next_sub * (STEP_SAMPLES * 0.5)) {
            int abs_bar = next_sub / 32;
            int sub = next_sub % 32;
            int step = sub / 2;
            int is_half = sub % 2;
            int lb = map_loop_bar(abs_bar);

            if (!is_half) {
                if (kick_p[lb % 2][step]) sc_trig(&sc, 0.95);

                if (step == 4 || step == 12) {
                    trig_snare(&dr, 0.90, 1);
                } else if ((lb == 3 || lb == 7) && (step == 10 || step == 14 || step == 15)) {
                    trig_snare(&dr, 0.66, 1);
                }

                int n = oct_lead[lb][step];
                if (n > -50) {
                    double pan = (n >= 36) ? 0.52 : -0.52;
                    lead_trig(&lead, lb, step, (double)n, 0.088, (n >= 36) ? 0.54 : 0.64, pan);
                }

                double hv = (step % 4 == 2) ? 0.40 : ((step % 2 == 0) ? 0.20 : 0.28);
                trig_hat(&dr, hv, (step == 14), ((step % 4) - 1.5) * 0.42);
            } else {
                int ratchet = (step >= 12) || (lb % 2 == 1 && (step == 6 || step == 7));
                if (ratchet) {
                    trig_hat(&dr, 0.26, 0, (step % 2) ? -0.55 : 0.55);
                }
            }
            next_sub++;
        }

        double dryL, dryR, drRevL, drRevR;
        drums_step(&dr, &dryL, &dryR, &drRevL, &drRevR);
        double scg = sc_gain(&sc);

        double lL, lR;
        double fc_l = 1150.0 + 420.0 * (0.5 - 0.5 * cos(TWO_PI * 0.125 * t));
        lead_step(&lead, 0.002, 0.065, 0.44, 0.075, 17.0, fc_l, 2900.0, 0.064, 3.2,
                  2.1, 0.48, 0.0, 0.0, t, &lL, &lR);

        double dL, dR;
        pp_proc(&pp, lL * 0.58, lR * 0.58, &dL, &dR);

        double rvL, rvR;
        rev_proc(&rev, drRevL + (lL + dL) * 0.30, drRevR + (lR + dR) * 0.30, &rvL, &rvR);

        bufL[i] = dryL * 0.70 + (lL * 0.92 + dL * 0.52 + rvL * 0.36) * scg;
        bufR[i] = dryR * 0.70 + (lR * 0.92 + dR * 0.52 + rvR * 0.36) * scg;
    }
}

/* ============================================================================
 * STEM 5: subnet3_base (CORE) — Heavy sub-octave bass, pounding 4/4, dark brass
 * ============================================================================ */
static void render_subnet3_base(double *bufL, double *bufR) {
    Drums dr; drums_init(&dr, 6001ULL);
    BassSynth bass; bass_init(&bass);
    PadSynth brass; pad_init(&brass, 6002ULL);
    Sidechain sc; sc_init(&sc, 0.82, 190.0);
    StereoChorus bchor; chorus_init(&bchor, 0.25, 9.5, 4.0);
    StereoChorus chor; chorus_init(&chor, 0.125, 11.5, 4.6);
    Reverb rev; rev_init(&rev, 0.84, 0.38);

    static const int b_hit[16] = { 1,0,1,1, 1,0,1,1, 1,0,1,1, 1,1,1,1 };
    static const int b_oct[16] = { 0,0,0,12, 0,0,0,12, 0,0,12,0, 0,0,12,0 };

    int next_step = 0;
    for (int i = 0; i < RENDER_SAMPLES; i++) {
        double t = (double)i / (double)SR;
        while ((double)i >= next_step * STEP_SAMPLES) {
            int abs_bar = next_step / 16;
            int step = next_step % 16;
            int lb = map_loop_bar(abs_bar);
            int root = BAR_ROOT_BASS[lb];

            if (step % 4 == 0) {
                trig_kick(&dr, 0.92, 165.0, 44.0, 0.025, 0.185, 1.85);
                sc_trig(&sc, 1.0);
            } else if ((lb == 3 || lb == 7) && (step == 14 || step == 15)) {
                trig_kick(&dr, 0.74, 158.0, 45.0, 0.019, 0.125, 1.75);
                sc_trig(&sc, 0.72);
            }

            if (step == 0 && (lb == 0 || lb == 4)) {
                trig_crash(&dr, 0.34);
            }
            if (step % 4 == 2) {
                trig_hat(&dr, 0.38, 1, (step % 8 == 2) ? -0.46 : 0.46);
            } else if (step % 2 == 1) {
                trig_hat(&dr, 0.14, 0, (step % 4 == 1) ? 0.40 : -0.40);
            }

            if (b_hit[step] || lb >= 4) {
                int note = root + b_oct[step];
                if (lb == 5 && step >= 12) note = (step % 2 == 0) ? 1 : 0;
                if (lb == 7 && step >= 14) note = (step == 14) ? 13 : 1;
                double acc = (step % 4 == 0 || step == 14) ? 1.0 : 0.60;
                bass_note(&bass, (double)note, 0.102, acc, 0, 0.0);
            }

            if (step == 0) {
                for (int c = 0; c < 4; c++) {
                    pad_trig(&brass, lb, step, (double)BAR_CHORDS[lb][c], 1.86, 0.28);
                }
                pad_trig(&brass, lb, step, (double)(BAR_ROOT_BASS[lb] + 12), 1.86, 0.22);
            }
            next_step++;
        }

        double dryL, dryR, drRevL, drRevR;
        drums_step(&dr, &dryL, &dryR, &drRevL, &drRevR);
        double scg = sc_gain(&sc);

        double b_low, b_hi;
        bass_step(&bass, 175.0, 1500.0, 0.080, 2.4, 0.56, 15.0, 1.95, 0.0, &b_low, &b_hi);
        double bcL, bcR;
        chorus_proc(&bchor, t, b_hi, b_hi, &bcL, &bcR);
        double bL = (b_low + b_hi * 0.62 + bcL * 0.56) * 0.45;
        double bR = (b_low + b_hi * 0.62 + bcR * 0.56) * 0.45;

        double brL, brR;
        double br_fc = 360.0 + 210.0 * (0.5 - 0.5 * cos(TWO_PI * 0.0625 * t));
        pad_step(&brass, 0.12, 0.35, 26.0, br_fc, 1380.0, 0.18, 2.3, 1.55, &brL, &brR);

        double cL, cR;
        chorus_proc(&chor, t, brL, brR, &cL, &cR);
        brL = brL * 0.62 + cL * 0.55;
        brR = brR * 0.62 + cR * 0.55;

        double rvL, rvR;
        rev_proc(&rev, brL * 0.46 + drRevL, brR * 0.46 + drRevR, &rvL, &rvR);

        bufL[i] = dryL * 0.68 + (bL + brL * 0.46 + rvL * 0.32) * scg;
        bufR[i] = dryR * 0.68 + (bR + brR * 0.46 + rvR * 0.32) * scg;
    }
}

/* ============================================================================
 * STEM 6: subnet3_high (CORE High-Threat) — Carpenter Brut supersaw hook, fills, arps
 * ============================================================================ */
static void render_subnet3_high(double *bufL, double *bufR) {
    Drums dr; drums_init(&dr, 7001ULL);
    LeadSynth hook; lead_init(&hook, 7002ULL);
    LeadSynth arp; lead_init(&arp, 7003ULL);
    Sidechain sc; sc_init(&sc, 0.52, 170.0);
    StereoChorus chor; chorus_init(&chor, 0.5, 9.0, 3.8);
    PingPong pp; pp_init(&pp, 16538, 16538, 0.34);
    Reverb rev; rev_init(&rev, 0.78, 0.36);

    static const int hook_n[8][16] = {
        { 36,-99,-99, 37, 36,-99, 34,-99,  31,-99,-99, 32, 31,-99, 27,-99 },
        { 24,-99, 27,-99, 31,-99, 36,-99,  37,-99, 36,-99, 34,-99, 31,-99 },
        { 32,-99,-99, 36, 39,-99, 44,-99,  43,-99, 39,-99, 36,-99, 32,-99 },
        { 31,-99,-99,-99, 34,-99, 31,-99,  27, 31, 34, 36, 37, 39, 41, 43 },
        { 48,-99,-99, 49, 48,-99, 46,-99,  43,-99,-99, 44, 43,-99, 39,-99 },
        { 36,-99, 39,-99, 43,-99, 48,-99,  49,-99, 48, 44, 43,-99, 39,-99 },
        { 44,-99,-99, 43, 39,-99, 36,-99,  44,-99, 48,-99, 43,-99, 39,-99 },
        { 49,-99, 49,-99, 44,-99, 41,-99,  49, 48, 44, 43, 41, 39, 37, 36 },
    };
    static const int arp_seq[16] = { 0,1,2,3, 3,2,1,2, 0,2,3,2, 1,2,3,1 };

    int next_step = 0;
    for (int i = 0; i < RENDER_SAMPLES; i++) {
        double t = (double)i / (double)SR;
        while ((double)i >= next_step * STEP_SAMPLES) {
            int abs_bar = next_step / 16;
            int step = next_step % 16;
            int lb = map_loop_bar(abs_bar);

            if (step % 4 == 0) sc_trig(&sc, 1.0);

            if ((lb == 3 || lb == 7) && step >= 8) {
                if (step == 8 || step == 9) {
                    trig_snare(&dr, 0.86, 0);
                } else if (step == 10 || step == 11) {
                    trig_tom(&dr, 0.84, 290.0, 210.0, 0.14, -0.48, 0.2);
                } else if (step == 12 || step == 13) {
                    trig_tom(&dr, 0.88, 240.0, 185.0, 0.15, 0.48, 0.25);
                } else {
                    trig_snare(&dr, 0.94, 0);
                }
            } else if (step == 4 || step == 12) {
                trig_snare(&dr, 0.92, 0);
            }

            int hn = hook_n[lb][step];
            if (hn > -50) {
                double dur = ((lb == 3 || lb == 7) && step >= 8) ? 0.11 : 0.24;
                lead_trig(&hook, lb, step, (double)hn, dur, 0.56, 0.0);
                lead_trig(&hook, lb, step, (double)(hn - 12), dur, 0.38, 0.0);
            }

            int an = BAR_CHORDS[lb][arp_seq[step]] + 12;
            double apan = ((step % 4) - 1.5) * 0.52;
            lead_trig(&arp, lb, step, (double)an, 0.070, 0.22, apan);

            trig_hat(&dr, (step % 4 == 2) ? 0.34 : 0.16, (step == 14), (step % 2) ? 0.45 : -0.45);

            next_step++;
        }

        double dryL, dryR, drRevL, drRevR;
        drums_step(&dr, &dryL, &dryR, &drRevL, &drRevR);
        double scg = sc_gain(&sc);

        double hL, hR;
        lead_step(&hook, 0.006, 0.14, 0.70, 0.16, 28.0, 1300.0, 3400.0, 0.15, 2.4,
                  2.0, 0.10, 0.5, 7.0, t, &hL, &hR);
        double hcL, hcR;
        chorus_proc(&chor, t, hL, hR, &hcL, &hcR);
        hL = hL * 0.68 + hcL * 0.44;
        hR = hR * 0.68 + hcR * 0.44;

        double aL, aR;
        lead_step(&arp, 0.002, 0.05, 0.20, 0.05, 12.0, 950.0, 2300.0, 0.052, 2.2,
                  1.5, 0.35, 0.0, 0.0, t, &aL, &aR);

        double dL, dR;
        pp_proc(&pp, hL * 0.42 + aL * 0.24, hR * 0.42 + aR * 0.24, &dL, &dR);

        double rvL, rvR;
        rev_proc(&rev, (hL + dL) * 0.34 + drRevL, (hR + dR) * 0.34 + drRevR, &rvL, &rvR);

        bufL[i] = dryL * 0.72 + (hL * 0.88 + aL * 0.44 + dL * 0.42 + rvL * 0.38) * scg;
        bufR[i] = dryR * 0.72 + (hR * 0.88 + aR * 0.44 + dR * 0.42 + rvR * 0.38) * scg;
    }
}

/* ============================================================================
 * STEM 7: boss_layer (BOSS Intensifier) — Distorted Eb tritone brass, war toms, ostinato
 * ============================================================================ */
static void render_boss_layer(double *bufL, double *bufR) {
    Drums dr; drums_init(&dr, 8001ULL);
    PadSynth brass; pad_init(&brass, 8002ULL);
    LeadSynth ost; lead_init(&ost, 8003ULL);
    Sidechain sc; sc_init(&sc, 0.45, 165.0);
    PingPong pp; pp_init(&pp, 16538, 11025, 0.40);
    Reverb rev; rev_init(&rev, 0.84, 0.36);
    Biquad bHpL, bHpR;
    biquad_hpf(&bHpL, 95.0, 0.7071);
    biquad_hpf(&bHpR, 95.0, 0.7071);

    static const int ost_pat[16] = { 48, 49, 48, 42,  48, 49, 43, 42,
                                     48, 49, 48, 42,  49, 48, 43, 42 };
    static const int tom_pat[2][16] = {
        { 1,0,0,0, 0,0,1,0, 0,0,0,0, 1,0,0,0 },
        { 1,0,0,0, 0,0,1,0, 0,0,1,0, 1,0,1,1 },
    };

    int next_step = 0;
    for (int i = 0; i < RENDER_SAMPLES; i++) {
        double t = (double)i / (double)SR;
        while ((double)i >= next_step * STEP_SAMPLES) {
            int abs_bar = next_step / 16;
            int step = next_step % 16;
            int lb = map_loop_bar(abs_bar);

            if (step % 4 == 0) sc_trig(&sc, 1.0);

            if (step == 0 && (lb % 2 == 0)) {
                pad_trig(&brass, lb, step, 6.0,  3.88, 0.30);  /* Eb2 */
                pad_trig(&brass, lb, step, 18.0, 3.88, 0.30);  /* Eb3 */
                pad_trig(&brass, lb, step, 24.0, 3.88, 0.18);  /* A3 tritone rub */
                pad_trig(&brass, lb, step, 30.0, 3.88, 0.22);  /* Eb4 */
            }

            int tp = tom_pat[(lb == 3 || lb == 7) ? 1 : 0][step];
            if (tp) {
                double f0 = (step == 0) ? 132.0 : ((step == 12) ? 118.0 : 148.0);
                double f1 = (step == 0) ? 62.0  : ((step == 12) ? 56.0  : 68.0);
                double pan = (step == 0) ? 0.0 : ((step % 4 == 2) ? -0.40 : 0.40);
                trig_tom(&dr, (step == 0) ? 0.88 : 0.72, f0, f1, 0.21, pan, 0.55);
            }

            double vel = (step % 4 == 0) ? 0.30 : ((step % 2 == 1) ? 0.20 : 0.16);
            double pan = ((step % 4) - 1.5) * 0.48;
            lead_trig(&ost, lb, step, (double)ost_pat[step], 0.056, vel, pan);

            next_step++;
        }

        double dryL, dryR, drRevL, drRevR;
        drums_step(&dr, &dryL, &dryR, &drRevL, &drRevR);
        double scg = sc_gain(&sc);

        double brL, brR;
        double br_fc = 420.0 + 760.0 * (0.5 - 0.5 * cos(TWO_PI * 0.125 * t))
                     + 200.0 * (0.5 + 0.5 * sin(TWO_PI * 0.25 * t));
        pad_step(&brass, 0.24, 0.44, 26.0, br_fc, 640.0, 0.30, 3.0, 2.25, &brL, &brR);
        brL = biquad_proc(&bHpL, brL);
        brR = biquad_proc(&bHpR, brR);

        double oL, oR;
        lead_step(&ost, 0.002, 0.042, 0.14, 0.055, 10.0, 2100.0, 3400.0, 0.044, 2.7,
                  1.7, 0.62, 0.0, 0.0, t, &oL, &oR);

        double dL, dR;
        pp_proc(&pp, oL * 0.55, oR * 0.55, &dL, &dR);

        double rvL, rvR;
        rev_proc(&rev, brL * 0.44 + drRevL * 0.80 + (oL + dL) * 0.34,
                       brR * 0.44 + drRevR * 0.80 + (oR + dR) * 0.34, &rvL, &rvR);

        bufL[i] = dryL * 0.68 + (brL * 0.48 + oL * 0.30 + dL * 0.26 + rvL * 0.36) * scg;
        bufR[i] = dryR * 0.68 + (brR * 0.48 + oR * 0.30 + dR * 0.26 + rvR * 0.36) * scg;
    }
}

int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "Usage: %s <stem_name> <out.wav>\n", argv[0]);
        return 2;
    }
    const char *stem = argv[1];
    const char *out_wav = argv[2];

    double *bufL = (double *)calloc((size_t)RENDER_SAMPLES, sizeof(double));
    double *bufR = (double *)calloc((size_t)RENDER_SAMPLES, sizeof(double));
    if (!bufL || !bufR) {
        fprintf(stderr, "OOM\n");
        return 1;
    }

    int hpf180 = 0;
    double drive = 1.15;
    double tape_lpf = 11500.0;
    int xfade = 661; /* 15 ms seamless loop wrap */
    uint64_t dseed = 9001ULL;

    if (strcmp(stem, "hub_ambient") == 0) {
        render_hub_ambient(bufL, bufR);
        drive = 1.06; tape_lpf = 9500.0; xfade = 1323; dseed = 9101ULL;
    } else if (strcmp(stem, "subnet1_base") == 0) {
        render_subnet1_base(bufL, bufR);
        drive = 1.14; tape_lpf = 11500.0; dseed = 9102ULL;
    } else if (strcmp(stem, "subnet1_high") == 0) {
        render_subnet1_high(bufL, bufR);
        hpf180 = 1; drive = 1.16; tape_lpf = 9200.0; dseed = 9103ULL;
    } else if (strcmp(stem, "subnet2_base") == 0) {
        render_subnet2_base(bufL, bufR);
        drive = 1.18; tape_lpf = 11500.0; dseed = 9104ULL;
    } else if (strcmp(stem, "subnet2_high") == 0) {
        render_subnet2_high(bufL, bufR);
        hpf180 = 1; drive = 1.20; tape_lpf = 9000.0; dseed = 9105ULL;
    } else if (strcmp(stem, "subnet3_base") == 0) {
        render_subnet3_base(bufL, bufR);
        drive = 1.20; tape_lpf = 11500.0; xfade = 1102; dseed = 9106ULL;
    } else if (strcmp(stem, "subnet3_high") == 0) {
        render_subnet3_high(bufL, bufR);
        hpf180 = 1; drive = 1.24; tape_lpf = 9200.0; xfade = 1102; dseed = 9107ULL;
    } else if (strcmp(stem, "boss_layer") == 0) {
        render_boss_layer(bufL, bufR);
        drive = 1.20; tape_lpf = 10000.0; dseed = 9108ULL;
    } else {
        fprintf(stderr, "Unknown stem: %s\n", stem);
        free(bufL); free(bufR);
        return 2;
    }

    int rc = master_and_write_wav(out_wav, bufL, bufR, hpf180, drive, tape_lpf, xfade, dseed);
    free(bufL);
    free(bufR);
    return rc;
}
"""


def analyze_wav(wav_path: Path) -> dict[str, float]:
    """Compute peak, RMS, stereo width, sub-120 Hz energy, and loop-seam delta."""
    with wave.open(str(wav_path), "rb") as wf:
        nframes = wf.getnframes()
        raw = wf.readframes(nframes)
    samples = struct.unpack("<" + "h" * (nframes * 2), raw)
    inv = 1.0 / 32767.0
    left = [samples[i] * inv for i in range(0, len(samples), 2)]
    right = [samples[i] * inv for i in range(1, len(samples), 2)]

    peak = max(max(abs(x) for x in left), max(abs(x) for x in right))
    rms_l = math.sqrt(sum(x * x for x in left) / nframes)
    rms_r = math.sqrt(sum(x * x for x in right) / nframes)
    rms = math.sqrt(0.5 * (rms_l * rms_l + rms_r * rms_r))
    diff = math.sqrt(sum((a - b) ** 2 for a, b in zip(left, right)) / nframes)
    mid = math.sqrt(sum((0.5 * (a + b)) ** 2 for a, b in zip(left, right)) / nframes)
    stereo_ratio = diff / max(mid, 1e-9)

    alpha = 1.0 - math.exp(-2.0 * math.pi * 120.0 / 44100.0)
    lp = 0.0
    sub_sq = 0.0
    for a, b in zip(left, right):
        m = 0.5 * (a + b)
        lp += alpha * (m - lp)
        sub_sq += lp * lp
    sub_rms = math.sqrt(sub_sq / nframes)

    seam_jump = max(abs(left[-1] - left[0]), abs(right[-1] - right[0]))
    db = lambda v: 20.0 * math.log10(max(v, 1e-9))
    return {
        "frames": float(nframes),
        "peak_db": db(peak),
        "rms_db": db(rms),
        "sub_db": db(sub_rms),
        "stereo_ratio": stereo_ratio,
        "seam_jump": seam_jump,
    }


def compile_engine(tmp_dir: Path) -> Path:
    cc = shutil.which("cc") or shutil.which("clang") or shutil.which("gcc")
    if not cc:
        raise RuntimeError("No C compiler (cc/clang/gcc) found in PATH")
    src = tmp_dir / "dsp_engine.c"
    exe = tmp_dir / "dsp_engine"
    src.write_text(C_DSP_SOURCE, encoding="utf-8")
    subprocess.run(
        [cc, "-O3", "-std=c99", str(src), "-lm", "-o", str(exe)],
        check=True,
    )
    return exe


def encode_ogg(wav_path: Path, ogg_path: Path, quality: str = "6") -> None:
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        raise RuntimeError("ffmpeg not found in PATH")
    cmd = [
        ffmpeg,
        "-y",
        "-loglevel",
        "error",
        "-i",
        str(wav_path),
        "-c:a",
        "vorbis",
        "-strict",
        "-2",
        "-q:a",
        quality,
        str(ogg_path),
    ]
    subprocess.run(cmd, check=True)


def main() -> int:
    parser = argparse.ArgumentParser(description="Render ROOTKIT darksynth music stems.")
    parser.add_argument(
        "--out-dir",
        type=Path,
        default=Path(__file__).resolve().parent.parent / "audio" / "music",
        help="Destination directory for .ogg stems (default: audio/music)",
    )
    parser.add_argument(
        "--stems",
        nargs="*",
        default=STEMS,
        choices=STEMS,
        help="Subset of stems to render (default: all 8)",
    )
    parser.add_argument(
        "--quality",
        default="6",
        help="Vorbis quality passed to ffmpeg -q:a (default: 6)",
    )
    args = parser.parse_args()
    args.out_dir.mkdir(parents=True, exist_ok=True)

    t0 = time.monotonic()
    with tempfile.TemporaryDirectory(prefix="rootkit_music_") as td:
        tmp_dir = Path(td)
        exe = compile_engine(tmp_dir)
        print(
            f"{'stem':<14} {'peak dB':>8} {'rms dB':>8} {'<120Hz':>8} "
            f"{'stereo':>7} {'seam':>7} {'ogg KB':>8}"
        )
        print("-" * 68)
        for stem in args.stems:
            wav_path = tmp_dir / f"{stem}.wav"
            ogg_path = args.out_dir / f"{stem}.ogg"
            subprocess.run([str(exe), stem, str(wav_path)], check=True)
            stats = analyze_wav(wav_path)
            encode_ogg(wav_path, ogg_path, quality=args.quality)
            kb = ogg_path.stat().st_size / 1024.0
            print(
                f"{stem:<14} {stats['peak_db']:>8.2f} {stats['rms_db']:>8.2f} "
                f"{stats['sub_db']:>8.2f} {stats['stereo_ratio']:>7.2f} "
                f"{stats['seam_jump']:>7.4f} {kb:>8.1f}"
            )

    elapsed = time.monotonic() - t0
    print(f"\nRendered {len(args.stems)} stem(s) to {args.out_dir} in {elapsed:.2f}s.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
