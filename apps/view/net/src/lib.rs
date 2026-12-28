//! What `chief-view` needs to answer a request safely. It starts
//! no process and writes no file, so `chief-view` can depend on it and still have
//! none of the code that starts, stops or edits runs.

pub mod head;
pub mod sha256;
pub mod whois;
