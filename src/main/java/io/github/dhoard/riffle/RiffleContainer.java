package io.github.dhoard.riffle;

/** A map or an array. Only a map can be the root of a Riffle document. */
public sealed interface RiffleContainer extends RiffleValue permits RiffleObject, RiffleArray {}
